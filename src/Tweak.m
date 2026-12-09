// Tweak.m
//
// Installs an NSURLProtocol in every URLSession the app creates. Matching GET
// requests to Vinted API hosts are re-issued on a private session; JSON responses
// are passed through HVRewriter before being handed back to the app.
//
// Only the ObjC runtime is used (no Substrate / ElleKit dependency), so the
// dylib works with any injector: Sideloadly, Feather, eSign, TrollFools, or
// a jailbreak tweak loader.
//
// Turn it off without removing it:
//   defaults write lt.manodrabuziai.fr HonestVintedDisabled -bool YES
// (or set that NSUserDefaults key from any in-app settings tool).

#import <Foundation/Foundation.h>
#import <objc/runtime.h>
#import <os/log.h>
#import "HVRewriter.h"

static NSString *const kHVHandledKey = @"HonestVintedHandled";
static __thread BOOL gHVBuildingInnerConfig = NO; // per-thread: only our own inner session skips injection

static os_log_t HVLog(void) {
    static os_log_t log;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ log = os_log_create("com.honestvinted", "tweak"); });
    return log;
}

static BOOL HVDisabled(void) {
    return [[NSUserDefaults standardUserDefaults] boolForKey:@"HonestVintedDisabled"];
}

static BOOL HVIsVintedAPIHost(NSString *host) {
    host = host.lowercaseString;
    if (![host containsString:@"vinted"]) return NO;
    // Image / static CDNs (images1.vinted.net, marketplace-web-assets.vinted.com …)
    if ([host hasSuffix:@"vinted.net"]) return NO;
    if ([host containsString:@"assets"] || [host containsString:@"static"] || [host containsString:@"images"]) return NO;
    return YES;
}

static BOOL HVPathLooksRelevant(NSString *path) {
    path = path.lowercaseString;
    static NSArray<NSString *> *skip;
    static NSArray<NSString *> *want;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        skip = @[@".jpg", @".jpeg", @".png", @".webp", @".gif", @".mp4", @"/photos", @"/upload",
                 @"/conversations", @"/msg_threads", @"/transactions", @"/checkout", @"/purchases",
                 @"/payments", @"/wallet", @"/oauth", @"/token", @"/escrow"];
        want = @[@"catalog", @"homepage", @"feed", @"items", @"wardrobe", @"favourite",
                 @"promoted_closets", @"closet", @"search", @"vertical", @"block", @"recommend"];
    });
    for (NSString *s in skip) if ([path containsString:s]) return NO;
    for (NSString *s in want) if ([path containsString:s]) return YES;
    return NO;
}

/// HTTPAdditionalHeaders of the session that owns `task` (e.g. auth / UA headers
/// configured on the app's URLSessionConfiguration). Best effort, private KVC.
static NSDictionary *HVAdditionalHeadersForTask(NSURLSessionTask *task) {
    if (!task) return nil;
    @try {
        id session = [task valueForKey:@"session"];
        if ([session isKindOfClass:[NSURLSession class]]) {
            return ((NSURLSession *)session).configuration.HTTPAdditionalHeaders;
        }
    } @catch (__unused NSException *e) {
    }
    return nil;
}

#pragma mark - Protocol

@interface HVURLProtocol : NSURLProtocol
@property (nonatomic, strong) NSURLSessionDataTask *innerTask;
@property (nonatomic, strong) NSThread *clientThread;
@property (nonatomic, copy) NSArray<NSString *> *clientModes;
@property (atomic, assign) BOOL stopped;
@end

@implementation HVURLProtocol

+ (NSURLSession *)innerSession {
    static NSURLSession *session;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSURLSessionConfiguration *cfg = [NSURLSessionConfiguration defaultSessionConfiguration];
        cfg.URLCache = nil;
        cfg.requestCachePolicy = NSURLRequestReloadIgnoringLocalCacheData;
        gHVBuildingInnerConfig = YES; // our sessionWithConfiguration: hook leaves this one alone
        session = [NSURLSession sessionWithConfiguration:cfg];
        gHVBuildingInnerConfig = NO;
    });
    return session;
}

+ (BOOL)canInitWithRequest:(NSURLRequest *)request {
    if ([NSURLProtocol propertyForKey:kHVHandledKey inRequest:request]) return NO;
    NSString *method = request.HTTPMethod ?: @"GET";
    if (![method isEqualToString:@"GET"]) return NO;
    NSURL *url = request.URL;
    NSString *scheme = url.scheme.lowercaseString;
    if (![scheme isEqualToString:@"https"] && ![scheme isEqualToString:@"http"]) return NO;
    if (!HVIsVintedAPIHost(url.host ?: @"")) return NO;
    if (!HVPathLooksRelevant(url.path ?: @"")) return NO;
    return !HVDisabled();
}

+ (NSURLRequest *)canonicalRequestForRequest:(NSURLRequest *)request {
    return request;
}

- (void)startLoading {
    NSMutableURLRequest *req = [self.request mutableCopy];
    [NSURLProtocol setProperty:@YES forKey:kHVHandledKey inRequest:req];

    NSDictionary *extra = HVAdditionalHeadersForTask(self.task);
    [extra enumerateKeysAndObjectsUsingBlock:^(id key, id value, BOOL *stop) {
        if ([key isKindOfClass:[NSString class]] && [value isKindOfClass:[NSString class]] &&
            [req valueForHTTPHeaderField:key] == nil) {
            [req setValue:value forHTTPHeaderField:key];
        }
    }];

    self.clientThread = [NSThread currentThread];
    NSMutableArray *modes = [NSMutableArray arrayWithObject:NSDefaultRunLoopMode];
    NSString *current = [[NSRunLoop currentRunLoop] currentMode];
    if (current && ![current isEqualToString:NSDefaultRunLoopMode]) [modes addObject:current];
    self.clientModes = modes;

    __block HVURLProtocol *strongSelf = self; // released once the result is delivered
    self.innerTask = [[HVURLProtocol innerSession] dataTaskWithRequest:req
                                                     completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        NSData *body = data;
        NSURLResponse *outResponse = response;
        if (!error && [response isKindOfClass:[NSHTTPURLResponse class]]) {
            NSHTTPURLResponse *http = (NSHTTPURLResponse *)response;
            NSString *type = [http valueForHTTPHeaderField:@"Content-Type"].lowercaseString ?: @"";
            if (http.statusCode >= 200 && http.statusCode < 300 && [type containsString:@"json"] && data.length) {
                NSData *rewritten = [[HVRewriter shared] rewriteJSONData:data];
                if (rewritten) {
                    body = rewritten;
                    os_log_debug(HVLog(), "rewrote %{public}@", http.URL.path);
                }
            }
            // URLSession already decoded the body; drop encoding / stale length.
            NSMutableDictionary *headers = [http.allHeaderFields mutableCopy];
            for (NSString *k in http.allHeaderFields) {
                NSString *lk = k.lowercaseString;
                if ([lk isEqualToString:@"content-encoding"] || [lk isEqualToString:@"content-length"]) {
                    [headers removeObjectForKey:k];
                }
            }
            headers[@"Content-Length"] = [NSString stringWithFormat:@"%lu", (unsigned long)body.length];
            outResponse = [[NSHTTPURLResponse alloc] initWithURL:http.URL
                                                      statusCode:http.statusCode
                                                     HTTPVersion:@"HTTP/1.1"
                                                    headerFields:headers] ?: response;
        }
        [strongSelf deliverResponse:outResponse data:body error:error];
        strongSelf = nil;
    }];
    [self.innerTask resume];
}

- (void)deliverResponse:(NSURLResponse *)response data:(NSData *)data error:(NSError *)error {
    void (^block)(void) = ^{
        if (self.stopped) return;
        id<NSURLProtocolClient> client = self.client;
        if (error) {
            [client URLProtocol:self didFailWithError:error];
            return;
        }
        if (response) {
            [client URLProtocol:self didReceiveResponse:response cacheStoragePolicy:NSURLCacheStorageNotAllowed];
        }
        if (data.length) [client URLProtocol:self didLoadData:data];
        [client URLProtocolDidFinishLoading:self];
    };
    NSThread *thread = self.clientThread;
    if (!thread || thread == [NSThread currentThread]) {
        block();
    } else {
        [self performSelector:@selector(hv_runBlock:)
                     onThread:thread
                   withObject:[block copy]
                waitUntilDone:NO
                        modes:self.clientModes ?: @[NSDefaultRunLoopMode]];
    }
}

- (void)hv_runBlock:(void (^)(void))block {
    block();
}

- (void)stopLoading {
    self.stopped = YES;
    [self.innerTask cancel];
    self.innerTask = nil;
}

@end

#pragma mark - Hooks

void HVInstallSideloadFixes(void);

/// Returns `cfg` (or a copy of it) with HVURLProtocol first in protocolClasses.
/// Background sessions do not support custom protocols, so they are left alone.
static NSURLSessionConfiguration *HVConfigWithProtocol(NSURLSessionConfiguration *cfg) {
    if (!cfg || gHVBuildingInnerConfig || cfg.identifier.length) return cfg;
    @try {
        NSArray *current = cfg.protocolClasses ?: @[];
        if ([current containsObject:[HVURLProtocol class]]) return cfg;
        NSURLSessionConfiguration *copy = [cfg copy];
        copy.protocolClasses = [@[[HVURLProtocol class]] arrayByAddingObjectsFromArray:current];
        return copy;
    } @catch (NSException *e) {
        os_log_error(HVLog(), "could not add protocol: %{public}@", e.reason);
        return cfg;
    }
}

static void HVHookSessionFactories(void) {
    Class cls = [NSURLSession class];

    SEL sel3 = @selector(sessionWithConfiguration:delegate:delegateQueue:);
    Method m3 = class_getClassMethod(cls, sel3);
    if (m3) {
        IMP orig3 = method_getImplementation(m3);
        method_setImplementation(m3, imp_implementationWithBlock(^NSURLSession *(id cls, NSURLSessionConfiguration *cfg,
                                                                                 id delegate, NSOperationQueue *queue) {
            return ((NSURLSession * (*)(id, SEL, id, id, id))orig3)(cls, sel3, HVConfigWithProtocol(cfg), delegate, queue);
        }));
    }

    SEL sel1 = @selector(sessionWithConfiguration:);
    Method m1 = class_getClassMethod(cls, sel1);
    if (m1) {
        IMP orig1 = method_getImplementation(m1);
        method_setImplementation(m1, imp_implementationWithBlock(^NSURLSession *(id cls, NSURLSessionConfiguration *cfg) {
            return ((NSURLSession * (*)(id, SEL, id))orig1)(cls, sel1, HVConfigWithProtocol(cfg));
        }));
    }
}

__attribute__((constructor)) static void HVInit(void) {
    @autoreleasepool {
        // Crash fixes first, and independent of the price feature.
        HVInstallSideloadFixes();

        @try {
            [NSURLProtocol registerClass:[HVURLProtocol class]]; // NSURLSession.sharedSession
            HVHookSessionFactories();                           // every other session
            os_log(HVLog(), "Honest Vinted loaded — feed prices include buyer protection + cheapest postage");
        } @catch (NSException *e) {
            os_log_error(HVLog(), "Honest Vinted failed to install: %{public}@", e.reason);
        }
    }
}
