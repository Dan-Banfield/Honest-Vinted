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
#import "HVDiagnostics.h"
#import "HVBlocker.h"
#import "HVPageCache.h"
#import <Network/Network.h>
#import <stdatomic.h>

static atomic_bool HVDisconnected;
static NSMutableArray<NSString *> *HVEvents;

// Never include raw paths, queries, headers, account IDs or bodies.
static void HVEvent(NSURLRequest *request, NSString *event) {
    if (!HVEvents) return;
    NSMutableArray *parts = [NSMutableArray array];
    static NSSet *words;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        words = [NSSet setWithArray:[@"api public v1 v2 v3 users me current orders order my_orders transactions purchases conversations items shipping shipping_labels shipping_label labels shipments profile inbox config configuration startup bootstrap home homepage feed flags features experiments translations oauth token checkout sales tracking qr_code parcels" componentsSeparatedByString:@" "]];
    });
    for (NSString *part in request.URL.pathComponents) {
        if (![part isEqual:@"/"]) [parts addObject:[words containsObject:part] ? part : @"*"];
    }
    NSString *line = [NSString stringWithFormat:@"%@ %@ %@", event, request.HTTPMethod ?: @"",
                      [parts componentsJoinedByString:@"/"]];
    @synchronized (HVEvents) {
        if ([HVEvents.lastObject isEqual:line]) return;
        [HVEvents addObject:line];
        if (HVEvents.count > 80) [HVEvents removeObjectAtIndex:0];
    }
}

NSString *HVOfflineReport(void) {
    @synchronized (HVEvents) {
        return [@"Offline request trace\n" stringByAppendingString:[HVEvents componentsJoinedByString:@"\n"]];
    }
}

static void HVMonitorConnection(void) {
    HVEvents = [NSMutableArray array];
    static nw_path_monitor_t monitor;
    monitor = nw_path_monitor_create();
    nw_path_monitor_set_queue(monitor, dispatch_get_global_queue(QOS_CLASS_UTILITY, 0));
    nw_path_monitor_set_update_handler(monitor, ^(nw_path_t path) {
        BOOL offline = nw_path_get_status(path) == nw_path_status_unsatisfied;
        atomic_store(&HVDisconnected, offline);
        HVEvent(nil, offline ? @"no network" : @"network available or pending");
    });
    nw_path_monitor_start(monitor);
}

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

static NSString *HVBlockedCategory(NSURL *url) {
    NSUserDefaults *u = [NSUserDefaults standardUserDefaults];
    return HVBlockCategory(url, [u boolForKey:@"HonestVintedAllowAds"], [u boolForKey:@"HonestVintedAllowTrackers"]);
}

static BOOL HVShowPromoted(void) {
    return [[NSUserDefaults standardUserDefaults] boolForKey:@"HonestVintedShowPromoted"];
}

/// Feeds where promoted cards are dropped. Never favourites or a member's wardrobe.
static BOOL HVPathDropsPromoted(NSString *path) {
    path = path.lowercaseString;
    if ([path containsString:@"favourite"] || [path containsString:@"wardrobe"] || [path containsString:@"/users/"]) return NO;
    return [path containsString:@"homepage"] || [path containsString:@"catalog"] || [path containsString:@"search"] ||
           [path containsString:@"feed"];
}

/// The app's translations download (localisation-assets.vinted.com/bundles/ios/<lang>.json).
static BOOL HVIsTranslationsRequest(NSURL *url) {
    return [url.host.lowercaseString hasPrefix:@"localisation-assets.vinted."] &&
           [url.path.lowercaseString hasSuffix:@".json"];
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
    NSURL *url = request.URL;
    NSString *scheme = url.scheme.lowercaseString;
    if (![scheme isEqualToString:@"https"] && ![scheme isEqualToString:@"http"]) return NO;
    NSString *blocked = HVBlockedCategory(url);
    if (blocked) {
        HVDiagCount([NSString stringWithFormat:@"blocked %@s", blocked], url.host ?: @"?");
        return YES;   // startLoading fails it at once
    }
    NSString *method = request.HTTPMethod ?: @"GET";
    if (HVIsTranslationsRequest(url) && [method isEqualToString:@"GET"]) {
        HVDiagSawRequest(request, YES, @"");
        return YES;
    }
    if (HVPageRequest(request)) return YES;
    if (HVIsVintedAPIHost(url.host) && atomic_load(&HVDisconnected)) HVEvent(request, @"outside cache");
    NSString *reason = nil;
    if (!HVIsVintedAPIHost(url.host ?: @"")) reason = @"host";
    else if (![method isEqualToString:@"GET"]) reason = @"method";
    else if (!HVPathLooksRelevant(url.path ?: @"")) reason = @"path";
    else if (HVDisabled() && HVShowPromoted()) reason = @"disabled";
    HVDiagSawRequest(request, reason == nil, reason);
    return reason == nil;
}

+ (NSURLRequest *)canonicalRequestForRequest:(NSURLRequest *)request {
    return request;
}

#pragma mark Postage lookup for listings the feed sent without it
//
// Primary: the call the app itself makes on the item page (seen on device):
//   GET https://api.edge.vinted.com/pricing/public/api/v1/items/{id}/services
// Backup:  POST /pricing/public/api/v1/order/services
//          {"item_ids":[id],"services":["all"],"order_value":{amount,currency_code}}
//          (order_value is required: "at least one of order value or seller order value must be provided").

static NSString *gHVPricingHost = @"api.edge.vinted.com";
static NSDate *gHVFallbackBlockedUntil;
static NSUInteger gHVFallbackConsecutiveFailures;
static NSUInteger gHVItemServicesFailures;
static NSUInteger gHVItemServicesSuccesses;
static NSMutableDictionary<NSString *, NSDate *> *gHVFallbackTried;   // item id -> when it was looked up
static NSLock *gHVFallbackLock;
static NSUInteger gHVInFlight;
static NSMutableArray *gHVQueue;
static const NSUInteger kHVMaxInFlight = 8;
static const NSUInteger kHVMaxLookupsPerResponse = 150;
static const double kHVLookupBudget = 6.0;   // seconds a response waits for postage

+ (NSURLSession *)fallbackSession {
    static NSURLSession *session;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSURLSessionConfiguration *cfg = [NSURLSessionConfiguration defaultSessionConfiguration];
        cfg.URLCache = nil;
        cfg.timeoutIntervalForRequest = 4;
        gHVBuildingInnerConfig = YES;
        session = [NSURLSession sessionWithConfiguration:cfg];
        gHVBuildingInnerConfig = NO;
    });
    return session;
}

static NSURL *HVShippingCacheURL(void) {
    NSURL *caches = [NSFileManager.defaultManager URLsForDirectory:NSCachesDirectory inDomains:NSUserDomainMask].firstObject;
    return [caches URLByAppendingPathComponent:@"HonestVinted-postage.plist"];
}

/// Writes the postage cache at most every 10 s.
static void HVSaveShippingCacheSoon(void) {
    static dispatch_queue_t queue;
    static BOOL pending;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ queue = dispatch_queue_create("honestvinted.cache", DISPATCH_QUEUE_SERIAL); });
    dispatch_async(queue, ^{
        if (pending) return;
        pending = YES;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(10 * NSEC_PER_SEC)), queue, ^{
            pending = NO;
            [[HVRewriter shared] saveShippingCacheToURL:HVShippingCacheURL()];
        });
    });
}

static void HVFallbackSetup(void);

/// Forgets every looked-up postage price (memory and disk). Used by the menu.
void HVClearPostageCache(void) {
    HVFallbackSetup();
    [[HVRewriter shared] clearShippingCache];
    [gHVFallbackLock lock];
    [gHVFallbackTried removeAllObjects];
    gHVFallbackBlockedUntil = nil;
    gHVFallbackConsecutiveFailures = 0;
    gHVItemServicesFailures = 0;
    gHVItemServicesSuccesses = 0;
    [gHVFallbackLock unlock];
    [[NSFileManager defaultManager] removeItemAtURL:HVShippingCacheURL() error:nil];
}

static void HVFallbackSetup(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        gHVFallbackTried = [NSMutableDictionary new];
        gHVFallbackLock = [NSLock new];
        gHVQueue = [NSMutableArray new];
    });
}

static BOOL HVFallbackAllowed(void) {
    HVFallbackSetup();
    if ([[NSUserDefaults standardUserDefaults] boolForKey:@"HonestVintedNoLookup"]) return NO;
    [gHVFallbackLock lock];
    BOOL ok = !(gHVFallbackBlockedUntil && gHVFallbackBlockedUntil.timeIntervalSinceNow > 0);
    [gHVFallbackLock unlock];
    return ok;
}

typedef void (^HVSlotWork)(void (^finished)(void));
static void HVSlotFinished(void);

static void HVRunSlot(HVSlotWork work) {
    work(^{ HVSlotFinished(); });
}

static void HVSlotFinished(void) {
    HVSlotWork next = nil;
    [gHVFallbackLock lock];
    if (gHVQueue.count) { next = gHVQueue.firstObject; [gHVQueue removeObjectAtIndex:0]; }
    else if (gHVInFlight) gHVInFlight--;
    [gHVFallbackLock unlock];
    if (next) HVRunSlot(next);
}

/// Runs at most kHVMaxInFlight lookups at once; `work` must call the block it is given when done.
static void HVLimited(HVSlotWork work) {
    [gHVFallbackLock lock];
    BOOL runNow = gHVInFlight < kHVMaxInFlight;
    if (runNow) gHVInFlight++;
    else [gHVQueue addObject:[work copy]];
    [gHVFallbackLock unlock];
    if (runNow) HVRunSlot(work);
}

static NSMutableURLRequest *HVPricingBaseRequest(NSURLRequest *original, NSString *path) {
    NSURLComponents *c = [NSURLComponents new];
    c.scheme = @"https";
    [gHVFallbackLock lock];
    c.host = gHVPricingHost;
    [gHVFallbackLock unlock];
    c.path = path;
    NSMutableURLRequest *r = [NSMutableURLRequest requestWithURL:c.URL];
    NSSet *drop = [NSSet setWithArray:@[@"content-length", @"content-type", @"if-none-match", @"if-modified-since",
                                        @"range", @"accept-encoding", @"accept", @"host"]];
    [original.allHTTPHeaderFields enumerateKeysAndObjectsUsingBlock:^(NSString *k, NSString *v, BOOL *stop) {
        if (![drop containsObject:k.lowercaseString]) [r setValue:v forHTTPHeaderField:k];
    }];
    [r setValue:@"application/json" forHTTPHeaderField:@"Accept"];
    [NSURLProtocol setProperty:@YES forKey:kHVHandledKey inRequest:r];
    return r;
}

static NSURLRequest *HVItemServicesRequest(NSURLRequest *original, NSString *itemId) {
    NSMutableURLRequest *r = HVPricingBaseRequest(original,
        [NSString stringWithFormat:@"/pricing/public/api/v1/items/%@/services", itemId]);
    r.HTTPMethod = @"GET";
    return r;
}

static NSURLRequest *HVOrderServicesRequest(NSURLRequest *original, NSDictionary *item) {
    NSMutableURLRequest *r = HVPricingBaseRequest(original, @"/pricing/public/api/v1/order/services");
    NSURLComponents *c = [NSURLComponents componentsWithURL:r.URL resolvingAgainstBaseURL:NO];
    c.queryItems = @[[NSURLQueryItem queryItemWithName:@"calculate-30days-lowest-price" value:@"false"]];
    r.URL = c.URL;
    r.HTTPMethod = @"POST";
    [r setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
    id itemId = item[@"rawId"];
    if ([itemId isKindOfClass:[NSString class]]) {
        NSScanner *sc = [NSScanner scannerWithString:itemId];
        long long n = 0;
        if ([sc scanLongLong:&n] && sc.isAtEnd) itemId = @(n);
    }
    NSMutableDictionary *body = [@{@"item_ids": @[itemId], @"services": @[@"all"]} mutableCopy];
    if (item[@"orderValue"]) body[@"order_value"] = item[@"orderValue"];
    r.HTTPBody = [NSJSONSerialization dataWithJSONObject:body options:0 error:nil];
    return r;
}

typedef NS_ENUM(NSInteger, HVLookupResult) {
    HVLookupFound,         // 2xx with postage
    HVLookupNoPostage,     // 2xx without postage: the service works, the item has none
    HVLookupFailed,        // the server answered with an error status
    HVLookupBlocked,       // 401 / 403 / 429
    HVLookupNetworkError,  // no answer (offline, timeout ...): says nothing about the endpoint
    HVLookupNotAttempted,  // no request could be made (no order value for the POST)
};

/// One HTTP lookup; reports the outcome through `done`.
static void HVLookupOnce(NSURLRequest *request, NSString *label, NSString *itemId, void (^done)(HVLookupResult)) {
    HVDiagIncrement([label stringByAppendingString:@"Requests"]);
    [[[HVURLProtocol fallbackSession] dataTaskWithRequest:request
                                        completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        NSInteger status = [response isKindOfClass:[NSHTTPURLResponse class]] ? ((NSHTTPURLResponse *)response).statusCode : 0;
        if (error) {
            HVDiagCount([label stringByAppendingString:@"Errors"], error.localizedDescription ?: @"error");
            done(HVLookupNetworkError);
            return;
        }
        HVDiagCount([label stringByAppendingString:@"HTTP"], [NSString stringWithFormat:@"%ld", (long)status]);
        NSString *text = data.length ? [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] : @"";
        if (status == 401 || status == 403 || status == 429) {
            HVDiagSetSample([NSString stringWithFormat:@"%@ response (%ld)", label, (long)status], text ?: @"");
            done(HVLookupBlocked);
            return;
        }
        if (status < 200 || status >= 300) {
            HVDiagSetSample([NSString stringWithFormat:@"%@ response (%ld)", label, (long)status], text ?: @"");
            done(HVLookupFailed);
            return;
        }
        id json = data.length ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
        HVDiagSetSample([label stringByAppendingString:@" response (2xx)"],
                        json ? [HVRewriter skeletonOfJSON:json maxLength:4000] : (text ?: @""));
        BOOL found = json && [[HVRewriter shared] rememberPricingResponse:json forItem:itemId];
        HVDiagIncrement([label stringByAppendingString:(found ? @"WithPostage" : @"WithoutPostage")]);
        done(found ? HVLookupFound : HVLookupNoPostage);
    }] resume];
}

/// Item-page call first; the order/services POST when that one is not usable.
static void HVLookupItem(NSDictionary *item, NSURLRequest *original, void (^done)(void)) {
    NSString *itemId = item[@"id"];
    void (^record)(HVLookupResult) = ^(HVLookupResult r) {
        [gHVFallbackLock lock];
        if (r == HVLookupBlocked) gHVFallbackBlockedUntil = [NSDate dateWithTimeIntervalSinceNow:120]; // back off 2 min
        // No usable answer: let a later page load try this item again.
        if (r != HVLookupFound && r != HVLookupNoPostage) [gHVFallbackTried removeObjectForKey:itemId];
        // Only error answers from the server count towards giving up. An item without
        // postage is a valid answer, and a lost connection says nothing about the service.
        if (r == HVLookupFound) gHVFallbackConsecutiveFailures = 0;
        else if (r == HVLookupFailed || r == HVLookupBlocked) gHVFallbackConsecutiveFailures++;
        if (gHVFallbackConsecutiveFailures >= 12) gHVFallbackBlockedUntil = [NSDate distantFuture];  // give up this run
        [gHVFallbackLock unlock];
        done();
    };
    // `unavailable`: what to report when the POST cannot be made for this item.
    void (^orderServices)(HVLookupResult) = ^(HVLookupResult unavailable) {
        if (!item[@"orderValue"]) { record(unavailable); return; }
        HVLookupOnce(HVOrderServicesRequest(original, item), @"orderServices", itemId, record);
    };
    [gHVFallbackLock lock];
    BOOL itemServicesBroken = gHVItemServicesSuccesses == 0 && gHVItemServicesFailures >= 5;
    [gHVFallbackLock unlock];
    if (itemServicesBroken) { orderServices(HVLookupNotAttempted); return; }

    HVLookupOnce(HVItemServicesRequest(original, itemId), @"itemServices", itemId, ^(HVLookupResult r) {
        [gHVFallbackLock lock];
        if (r == HVLookupFound || r == HVLookupNoPostage) gHVItemServicesSuccesses++;
        else if (r == HVLookupFailed) gHVItemServicesFailures++;   // an HTTP error answer, not a lost connection
        [gHVFallbackLock unlock];
        if (r == HVLookupFailed) orderServices(HVLookupFailed);
        else record(r);
    });
}

/// Looks up postage for `items` (at most kHVMaxLookupsPerResponse), then calls `done`
/// exactly once (after all lookups or after kHVLookupBudget, whichever is first).
/// Lookups still running at that point finish in the background and fill the cache.
static void HVFetchShipping(NSArray<NSDictionary *> *items, NSURLRequest *original, void (^done)(void)) {
    HVFallbackSetup();
    NSMutableArray *todo = [NSMutableArray new];
    // A lookup is good for as long as the postage it cached: after that the item
    // shows up as missing again and must be looked up again.
    NSTimeInterval maxAge = [HVRewriter shared].cacheMaxAge;
    NSDate *now = [NSDate date];
    [gHVFallbackLock lock];
    if (gHVFallbackTried.count > 5000) {
        for (NSString *key in [gHVFallbackTried allKeys]) {
            if ([now timeIntervalSinceDate:gHVFallbackTried[key]] >= maxAge) [gHVFallbackTried removeObjectForKey:key];
        }
    }
    for (NSDictionary *item in items) {
        if (todo.count >= kHVMaxLookupsPerResponse) break;
        NSDate *tried = gHVFallbackTried[item[@"id"]];
        if (tried && [now timeIntervalSinceDate:tried] < maxAge) continue;
        gHVFallbackTried[item[@"id"]] = now;
        [todo addObject:item];
    }
    [gHVFallbackLock unlock];
    if (!todo.count) { done(); return; }

    dispatch_group_t group = dispatch_group_create();
    NSLock *onceLock = [NSLock new];
    __block BOOL finished = NO;
    void (^finishOnce)(void) = ^{
        [onceLock lock];
        BOOL first = !finished;
        finished = YES;
        [onceLock unlock];
        if (first) done();
    };
    for (NSDictionary *item in todo) {
        dispatch_group_enter(group);
        HVLimited(^(void (^slotDone)(void)) {
            if (!HVFallbackAllowed()) {
                [gHVFallbackLock lock];
                [gHVFallbackTried removeObjectForKey:item[@"id"]]; // not attempted: try again later
                [gHVFallbackLock unlock];
                slotDone();
                dispatch_group_leave(group);
                return;
            }
            HVLookupItem(item, original, ^{
                slotDone();
                dispatch_group_leave(group);
            });
        });
    }
    dispatch_group_notify(group, dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), finishOnce);
    dispatch_group_notify(group, dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{ HVSaveShippingCacheSoon(); });
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(kHVLookupBudget * NSEC_PER_SEC)),
                   dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), finishOnce);
}

/// The app's own item-page pricing call: cache its postage for that item.
static void HVLearnFromAppPricingCall(NSHTTPURLResponse *http, id root) {
    NSArray<NSString *> *parts = http.URL.pathComponents;   // "/", "pricing", "public", "api", "v1", "items", id, "services"
    NSUInteger i = [parts indexOfObject:@"items"];
    if (![parts containsObject:@"pricing"] || i == NSNotFound || i + 2 >= parts.count ||
        ![parts[i + 2] isEqualToString:@"services"]) return;
    HVFallbackSetup();
    [gHVFallbackLock lock];
    gHVPricingHost = http.URL.host ?: gHVPricingHost;
    [gHVFallbackLock unlock];
    HVDiagSetSample(@"app pricing call (2xx)", [HVRewriter skeletonOfJSON:root maxLength:4000]);
    BOOL found = [[HVRewriter shared] rememberPricingResponse:root forItem:parts[i + 1]];
    HVDiagIncrement(found ? @"appPricingCallsWithPostage" : @"appPricingCallsWithoutPostage");
    if (found) HVSaveShippingCacheSoon();
}

- (void)startLoading {
    if (HVBlockedCategory(self.request.URL)) {
        NSError *err = [NSError errorWithDomain:NSURLErrorDomain code:NSURLErrorCannotFindHost
                                       userInfo:@{NSURLErrorFailingURLErrorKey: self.request.URL ?: [NSNull null]}];
        [self.client URLProtocol:self didFailWithError:err];
        return;
    }
    NSMutableURLRequest *req = [self.request mutableCopy];
    [NSURLProtocol setProperty:@YES forKey:kHVHandledKey inRequest:req];
    BOOL translations = HVIsTranslationsRequest(req.URL);
    if (translations) {
        // Always fetch a full copy: a 304 would keep whatever the app cached before,
        // including a copy an older build of this dylib relabelled for every card.
        // The bundle itself is passed through unchanged: "incl." -> "total" is done
        // per label (HVLabels.m), only for prices that really are totals.
        [req setValue:nil forHTTPHeaderField:@"If-None-Match"];
        [req setValue:nil forHTTPHeaderField:@"If-Modified-Since"];
        req.cachePolicy = NSURLRequestReloadIgnoringLocalCacheData;
    }

    NSDictionary *extra = HVAdditionalHeadersForTask(self.task);
    [extra enumerateKeysAndObjectsUsingBlock:^(id key, id value, BOOL *stop) {
        if ([key isKindOfClass:[NSString class]] && [value isKindOfClass:[NSString class]] &&
            [req valueForHTTPHeaderField:key] == nil) {
            [req setValue:value forHTTPHeaderField:key];
        }
    }];

    BOOL page = HVPageRequest(req);
    // Snapshot cookie identity before starting the task, even if login changes in flight.
    NSMutableURLRequest *cacheRequest = page ? [req mutableCopy] : nil;
    if (page && req.HTTPShouldHandleCookies && ![req valueForHTTPHeaderField:@"Authorization"] &&
        ![req valueForHTTPHeaderField:@"Cookie"]) {
        NSArray *cookies = [NSHTTPCookieStorage.sharedHTTPCookieStorage cookiesForURL:req.URL];
        NSString *cookie = [NSHTTPCookie requestHeaderFieldsWithCookies:cookies ?: @[]][@"Cookie"];
        [cacheRequest setValue:cookie forHTTPHeaderField:@"Cookie"];
    }
    BOOL rewritePage = page && HVPathLooksRelevant(req.URL.path) &&
        ([req.URL.path.pathComponents containsObject:@"items"] ||
         [req.URL.path.pathComponents containsObject:@"homepage"] ||
         [req.URL.path.pathComponents containsObject:@"feed"]);
    self.clientThread = [NSThread currentThread];
    NSMutableArray *modes = [NSMutableArray arrayWithObject:NSDefaultRunLoopMode];
    NSString *current = [[NSRunLoop currentRunLoop] currentMode];
    if (current && ![current isEqualToString:NSDefaultRunLoopMode]) [modes addObject:current];
    self.clientModes = modes;
    HVDiagIncrement(@"requestsIntercepted");

    if (page) {
        if (!HVPageHasKey(cacheRequest)) {
            HVEvent(req, @"no session key");
        } else if (atomic_load(&HVDisconnected)) {
            NSCachedURLResponse *hit = HVReadPage(cacheRequest);
            HVEvent(req, hit ? @"offline hit" : @"offline miss");
            if (hit) {
                HVDiagIncrement(@"offlinePageHits");
                [self deliverResponse:hit.response data:hit.data error:nil];
                return;
            }
        } else {
            HVEvent(req, @"request");
        }
    }
    __block HVURLProtocol *strongSelf = self; // released once the result is delivered
    NSURLRequest *sent = [req copy];
    self.innerTask = [[HVURLProtocol innerSession] dataTaskWithRequest:req
                                                     completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        if (page && !response && HVPageOfflineError(error)) {
            NSCachedURLResponse *cached = HVReadPage(cacheRequest);
            HVEvent(req, cached ? @"fallback hit" : @"fallback miss");
            HVDiagIncrement(cached ? @"offlinePageHits" : @"offlinePageMisses");
            if (cached) {
                [strongSelf deliverResponse:cached.response data:cached.data error:nil];
                strongSelf = nil;
                return;
            }
        }
        void (^finish)(NSData *, NSString *) = ^(NSData *body, NSString *note) {
            NSURLResponse *outResponse = response;
            if (!error && [response isKindOfClass:[NSHTTPURLResponse class]]) {
                NSHTTPURLResponse *http = (NSHTTPURLResponse *)response;
                if (page) {
                    BOOL saved = HVStorePage(cacheRequest, http, body);
                    HVEvent(req, saved ? @"saved" : [NSString stringWithFormat:@"not saved HTTP %ld", (long)http.statusCode]);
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
                if (!page) HVDiagLogHandled([NSString stringWithFormat:@"%ld %@ %@ %luB %@", (long)http.statusCode,
                                  HVDiagSafePath(http.URL),
                                  [http valueForHTTPHeaderField:@"Content-Type"] ?: @"-",
                                  (unsigned long)data.length, note ?: @""]);
            } else if (error) {
                HVDiagCount(@"responseErrors", error.localizedDescription ?: @"error");
            }
            [strongSelf deliverResponse:outResponse data:body error:error];
            strongSelf = nil;
        };

        if ((page && !rewritePage) || error || ![response isKindOfClass:[NSHTTPURLResponse class]]) { finish(data, nil); return; }
        NSHTTPURLResponse *http = (NSHTTPURLResponse *)response;
        if (translations) {
            finish(data, @"translations passthrough");
            return;
        }
        NSString *type = [http valueForHTTPHeaderField:@"Content-Type"].lowercaseString ?: @"";
        if (http.statusCode < 200 || http.statusCode >= 300 || ![type containsString:@"json"] || !data.length) {
            finish(data, @"passthrough");
            return;
        }
        HVRewriter *rw = [HVRewriter shared];
        NSInteger mode = [[NSUserDefaults standardUserDefaults] integerForKey:@"HonestVintedMode"];
        rw.mode = (mode >= HVRewriteModeMinimal && mode <= HVRewriteModeFull) ? (HVRewriteMode)mode : HVRewriteModeMinimal;
        rw.keepItemPrice = ![[NSUserDefaults standardUserDefaults] boolForKey:@"HonestVintedTotalEverywhere"];
        id root = [rw mutableJSONFromData:data];
        if (!root) { finish(data, @"unparsable"); return; }
        HVDiagIncrement(@"jsonResponses");
        HVLearnFromAppPricingCall(http, root);

        // Promoted listings / wardrobes out first, so nothing is looked up for them.
        NSUInteger dropped = 0;
        if (!HVShowPromoted()) {
            NSString *path = http.URL.path ?: @"";
            if ([path.lowercaseString containsString:@"promoted_closets"]) dropped = [rw emptyTopLevelArraysIn:root];
            else if (HVPathDropsPromoted(path)) dropped = [rw dropPromotedListingsIn:root];
            if (dropped) HVDiagCount(@"promotedDropped", [NSString stringWithFormat:@"%lu", (unsigned long)dropped]);
        }
        BOOL rewriteOn = !HVDisabled();

        void (^rewriteAndFinish)(NSString *) = ^(NSString *prefix) {
            NSUInteger n = rewriteOn ? [rw rewriteJSONObject:root] : 0;
            if (n == 0 && data.length > 8000) {
                // Big response with no recognised listings: keep its structure for the report.
                NSString *key = [@"unrecognised " stringByAppendingString:http.URL.path ?: @"?"];
                HVDiagSetSample(key, [HVRewriter skeletonOfJSON:root maxLength:5000]);
            }
            NSData *out = (n || dropped) ? [NSJSONSerialization dataWithJSONObject:root options:0 error:nil] : nil;
            finish(out ?: data, [NSString stringWithFormat:@"%@rewrote %lu%@", prefix ?: @"", (unsigned long)n,
                                 dropped ? [NSString stringWithFormat:@" · dropped %lu promoted", (unsigned long)dropped] : @""]);
        };

        NSArray *missing = rewriteOn ? [rw listingsMissingShippingIn:root] : @[];
        if (missing.count && HVFallbackAllowed()) {
            HVFetchShipping(missing, sent, ^{
                rewriteAndFinish([NSString stringWithFormat:@"lookup %lu · ", (unsigned long)missing.count]);
            });
        } else {
            rewriteAndFinish(nil);
        }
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
void HVInstallKeychainFix(void);
void HVInstallAppGroupFix(void);
void HVInstallMenu(void);
void HVInstallLabelFix(void);

/// Returns `cfg` (or a copy of it) with HVURLProtocol first in protocolClasses.
/// Background sessions do not support custom protocols, so they are left alone.
static NSURLSessionConfiguration *HVConfigWithProtocol(NSURLSessionConfiguration *cfg) {
    if (!cfg || gHVBuildingInnerConfig) return cfg;
    if (cfg.identifier.length) { HVDiagIncrement(@"sessionsSkippedBackground"); return cfg; }
    @try {
        NSArray *current = cfg.protocolClasses ?: @[];
        if ([current containsObject:[HVURLProtocol class]]) return cfg;
        HVDiagIncrement(@"sessionsPatched");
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

/// Liquid Glass: Vinted gates its iOS 26 design behind the remote flag
/// "ios_liquid_glass_design_prod". The app caches the flag in
/// NSUserDefaults.standard under that same key and, once at launch, answers
/// -[NSBundle objectForInfoDictionaryKey:@"UIDesignRequiresCompatibility"] with
/// its inverse (the Info.plist itself says YES). VintedUI's
/// DesignAppearance.isLiquidGlassApplied is derived from that answer. The app then
/// writes the account's live flag back for the next launch, so set it on every
/// launch, before the app's code runs.
static void HVForceLiquidGlass(void) {
    NSUserDefaults *u = [NSUserDefaults standardUserDefaults];
    if ([u boolForKey:@"HonestVintedNoLiquidGlass"]) return;
    [u setBool:YES forKey:@"ios_liquid_glass_design_prod"];
}

__attribute__((constructor)) static void HVInit(void) {
    @autoreleasepool {
        HVForceLiquidGlass();
        // Crash fixes first, and independent of the price feature.
        HVInstallSideloadFixes();
        @try {
            HVInstallKeychainFix();   // stay signed in after re-signing
            HVInstallAppGroupFix();
        } @catch (__unused NSException *e) {
        }

        @try {
            dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
                [[HVRewriter shared] loadShippingCacheFromURL:HVShippingCacheURL()];
            });
            HVMonitorConnection();
            [NSURLProtocol registerClass:[HVURLProtocol class]]; // NSURLSession.sharedSession
            HVHookSessionFactories();                           // every other session
            HVDiagInstallOverlay(^NSDictionary *{ return [[HVRewriter shared] statsSnapshot]; });
            HVInstallMenu();                                    // hold the Home tab
            HVInstallLabelFix();                                // "incl." -> "total"
            os_log(HVLog(), "Honest Vinted loaded — feed prices include buyer protection + cheapest postage");
        } @catch (NSException *e) {
            os_log_error(HVLog(), "Honest Vinted failed to install: %{public}@", e.reason);
        }
    }
}
