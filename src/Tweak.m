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
static __thread BOOL gHVBuildingInnerConfig = NO; // per-thread: only our own config build skips injection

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
        gHVBuildingInnerConfig = YES;
        NSURLSessionConfiguration *cfg = [NSURLSessionConfiguration defaultSessionConfiguration];
        cfg.protocolClasses = @[];
        gHVBuildingInnerConfig = NO;
        cfg.URLCache = nil;
        cfg.requestCachePolicy = NSURLRequestReloadIgnoringLocalCacheData;
        session = [NSURLSession sessionWithConfiguration:cfg];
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

static IMP gOrigSetProtocolClasses;

static void HVSetProtocolClasses(NSURLSessionConfiguration *self, SEL _cmd, NSArray *classes) {
    NSArray *value = classes;
    if (!gHVBuildingInnerConfig) {
        Class proto = [HVURLProtocol class];
        if (![value containsObject:proto]) {
            value = [@[proto] arrayByAddingObjectsFromArray:value ?: @[]];
        }
    }
    ((void (*)(id, SEL, NSArray *))gOrigSetProtocolClasses)(self, _cmd, value);
}

static void HVInjectProtocol(NSURLSessionConfiguration *cfg) {
    if (!cfg || gHVBuildingInnerConfig) return;
    NSArray *current = cfg.protocolClasses ?: @[];
    if (![current containsObject:[HVURLProtocol class]]) {
        cfg.protocolClasses = [@[[HVURLProtocol class]] arrayByAddingObjectsFromArray:current];
    }
}

static void HVHookConfigFactory(SEL sel) {
    Class meta = object_getClass([NSURLSessionConfiguration class]);
    Method m = class_getInstanceMethod(meta, sel);
    if (!m) return;
    IMP orig = method_getImplementation(m);
    IMP repl = imp_implementationWithBlock(^NSURLSessionConfiguration *(id cls) {
        NSURLSessionConfiguration *cfg = ((NSURLSessionConfiguration * (*)(id, SEL))orig)(cls, sel);
        HVInjectProtocol(cfg);
        return cfg;
    });
    method_setImplementation(m, repl);
}

static void HVHookSetter(void) {
    SEL sel = @selector(setProtocolClasses:);
    // The concrete configuration class may override the setter; hook whichever
    // implementation instances actually use.
    gHVBuildingInnerConfig = YES;
    Class concrete = [[NSURLSessionConfiguration defaultSessionConfiguration] class];
    gHVBuildingInnerConfig = NO;
    Method m = class_getInstanceMethod(concrete ?: [NSURLSessionConfiguration class], sel);
    if (!m) return;
    gOrigSetProtocolClasses = method_setImplementation(m, (IMP)HVSetProtocolClasses);
}

__attribute__((constructor)) static void HVInit(void) {
    @autoreleasepool {
        [NSURLProtocol registerClass:[HVURLProtocol class]]; // NSURLSession.sharedSession / NSURLConnection
        HVHookSetter();
        HVHookConfigFactory(@selector(defaultSessionConfiguration));
        HVHookConfigFactory(@selector(ephemeralSessionConfiguration));
        os_log(HVLog(), "Honest Vinted loaded — feed prices now include buyer protection + cheapest postage");
    }
}
