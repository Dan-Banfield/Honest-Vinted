// HVDiagnostics.m

#import "HVDiagnostics.h"
#import <UIKit/UIKit.h>

#ifndef HV_BUILD
#define HV_BUILD "dev"
#endif

static NSLock *gLock;
static NSMutableDictionary<NSString *, NSNumber *> *gCounters;
static NSMutableDictionary<NSString *, NSMutableDictionary<NSString *, NSNumber *> *> *gBuckets;
static NSMutableOrderedSet<NSString *> *gHosts;
static NSMutableArray<NSString *> *gAccepted;
static NSMutableArray<NSString *> *gRejected;
static NSMutableArray<NSString *> *gHandled;
static NSMutableDictionary<NSString *, NSString *> *gSamples;
static NSDate *gStart;

static void HVDiagSetup(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        gLock = [NSLock new];
        gCounters = [NSMutableDictionary new];
        gBuckets = [NSMutableDictionary new];
        gHosts = [NSMutableOrderedSet new];
        gAccepted = [NSMutableArray new];
        gRejected = [NSMutableArray new];
        gHandled = [NSMutableArray new];
        gSamples = [NSMutableDictionary new];
        gStart = [NSDate date];
    });
}

static void HVPush(NSMutableArray *ring, NSString *line, NSUInteger cap) {
    if (ring.count && [ring.lastObject isEqualToString:line]) return;
    [ring addObject:line];
    while (ring.count > cap) [ring removeObjectAtIndex:0];
}

void HVDiagIncrement(NSString *key) {
    HVDiagSetup();
    [gLock lock];
    gCounters[key] = @(gCounters[key].unsignedIntegerValue + 1);
    [gLock unlock];
}

void HVDiagCount(NSString *key, NSString *value) {
    HVDiagSetup();
    [gLock lock];
    NSMutableDictionary *b = gBuckets[key];
    if (!b) gBuckets[key] = b = [NSMutableDictionary new];
    b[value ?: @"?"] = @([b[value ?: @"?"] unsignedIntegerValue] + 1);
    [gLock unlock];
}

NSString *HVDiagSafePath(NSURL *url) {
    NSURLComponents *c = [NSURLComponents componentsWithURL:url resolvingAgainstBaseURL:NO];
    NSMutableArray *names = [NSMutableArray new];
    for (NSURLQueryItem *q in c.queryItems) [names addObject:q.name];
    NSString *path = c.percentEncodedPath.length ? c.percentEncodedPath : @"/";
    return names.count ? [NSString stringWithFormat:@"%@?%@", path, [names componentsJoinedByString:@"&"]] : path;
}

void HVDiagSawRequest(NSURLRequest *request, BOOL accepted, NSString *reason) {
    HVDiagSetup();
    NSString *host = request.URL.host.lowercaseString ?: @"?";
    NSString *line = [NSString stringWithFormat:@"%@ %@%@%@", request.HTTPMethod ?: @"GET", host,
                      HVDiagSafePath(request.URL), reason.length ? [@"  [" stringByAppendingFormat:@"%@]", reason] : @""];
    [gLock lock];
    if (gHosts.count < 60) [gHosts addObject:host];
    gCounters[@"requestsSeen"] = @(gCounters[@"requestsSeen"].unsignedIntegerValue + 1);
    if (accepted) HVPush(gAccepted, line, 40);
    else if ([host containsString:@"vinted"]) HVPush(gRejected, line, 40);
    [gLock unlock];
}

void HVDiagLogHandled(NSString *line) {
    HVDiagSetup();
    [gLock lock];
    HVPush(gHandled, line, 40);
    [gLock unlock];
}

void HVDiagSetSample(NSString *key, NSString *value) {
    HVDiagSetup();
    if (!value) return;
    if (value.length > 6000) value = [[value substringToIndex:6000] stringByAppendingString:@"…"];
    [gLock lock];
    if (!gSamples[key]) gSamples[key] = value;
    [gLock unlock];
}

NSString *HVDiagReport(NSDictionary *rewriterStats) {
    HVDiagSetup();
    NSMutableString *r = [NSMutableString new];
    NSDictionary *info = NSBundle.mainBundle.infoDictionary;
    [r appendFormat:@"Honest Vinted diagnostics (build %s)\n", HV_BUILD];
    [r appendFormat:@"app %@ (%@) · iOS %@ · up %.0fs\n\n", info[@"CFBundleShortVersionString"], info[@"CFBundleVersion"],
                    UIDevice.currentDevice.systemVersion, -gStart.timeIntervalSinceNow];
    [gLock lock];
    [r appendString:@"== counters\n"];
    for (NSString *k in [gCounters.allKeys sortedArrayUsingSelector:@selector(compare:)])
        [r appendFormat:@"%@: %@\n", k, gCounters[k]];
    for (NSString *k in [gBuckets.allKeys sortedArrayUsingSelector:@selector(compare:)])
        [r appendFormat:@"%@: %@\n", k, [gBuckets[k] description]];
    [r appendString:@"\n== rewriter\n"];
    for (NSString *k in [rewriterStats.allKeys sortedArrayUsingSelector:@selector(compare:)]) {
        if ([k isEqualToString:@"sampleListing"]) continue;
        [r appendFormat:@"%@: %@\n", k, rewriterStats[k]];
    }
    [r appendFormat:@"\n== hosts seen\n%@\n", [gHosts.array componentsJoinedByString:@"\n"]];
    [r appendFormat:@"\n== handled responses (newest last)\n%@\n", [gHandled componentsJoinedByString:@"\n"]];
    [r appendFormat:@"\n== accepted requests\n%@\n", [gAccepted componentsJoinedByString:@"\n"]];
    [r appendFormat:@"\n== vinted requests not intercepted\n%@\n", [gRejected componentsJoinedByString:@"\n"]];
    for (NSString *k in [gSamples.allKeys sortedArrayUsingSelector:@selector(compare:)])
        [r appendFormat:@"\n== sample %@\n%@\n", k, gSamples[k]];
    [gLock unlock];
    if (rewriterStats[@"sampleListing"]) [r appendFormat:@"\n== sample listing (before rewrite)\n%@\n", rewriterStats[@"sampleListing"]];
    return r;
}

#pragma mark - Overlay

static UIWindow *gBadgeWindow;
static NSDictionary *_Nullable (^gStatsProvider)(void);

@interface HVBadgeController : UIViewController
@property (nonatomic, strong) UIButton *button;
@property (nonatomic, strong) NSTimer *timer;
@end

static UIViewController *HVTopController(void) {
    UIWindow *key = nil;
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:[UIWindowScene class]]) continue;
        for (UIWindow *w in ((UIWindowScene *)scene).windows) {
            if (w.isKeyWindow && w != gBadgeWindow) key = w;
        }
    }
    UIViewController *vc = key.rootViewController;
    while (vc.presentedViewController && !vc.presentedViewController.isBeingDismissed) vc = vc.presentedViewController;
    return vc;
}

@implementation HVBadgeController

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = UIColor.clearColor;
    UIButton *b = [UIButton buttonWithType:UIButtonTypeSystem];
    b.frame = self.view.bounds;
    b.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    b.layer.cornerRadius = 14;
    b.titleLabel.font = [UIFont monospacedDigitSystemFontOfSize:12 weight:UIFontWeightSemibold];
    [b setTitleColor:UIColor.whiteColor forState:UIControlStateNormal];
    [b addTarget:self action:@selector(tapped) forControlEvents:UIControlEventTouchUpInside];
    [self.view addSubview:b];
    self.button = b;
    [self refresh];
    self.timer = [NSTimer scheduledTimerWithTimeInterval:1.5 target:self selector:@selector(refresh) userInfo:nil repeats:YES];
}

- (void)refresh {
    NSDictionary *s = gStatsProvider ? gStatsProvider() : nil;
    NSUInteger seen = [s[@"listingsSeen"] unsignedIntegerValue];
    NSUInteger done = [s[@"listingsRewritten"] unsignedIntegerValue];
    [self.button setTitle:[NSString stringWithFormat:@"HV %lu/%lu", (unsigned long)done, (unsigned long)seen]
                 forState:UIControlStateNormal];
    UIColor *c = done ? [UIColor colorWithRed:0.15 green:0.6 blue:0.35 alpha:0.9]
               : seen ? [UIColor colorWithRed:0.85 green:0.45 blue:0.1 alpha:0.9]
                      : [UIColor colorWithWhite:0.3 alpha:0.85];
    self.button.backgroundColor = c;
}

- (void)tapped {
    NSDictionary *s = gStatsProvider ? gStatsProvider() : nil;
    NSString *msg = [NSString stringWithFormat:
        @"Listings seen: %@\nwith pricing block: %@\npostage in response: %@\npostage from lookup/cache: %@\nskipped (no postage): %@\nrewritten: %@\n\nTap “Copy report” and paste it to whoever is debugging this.",
        s[@"listingsSeen"] ?: @0, s[@"listingsWithPricing"] ?: @0, s[@"listingsWithShippingInResponse"] ?: @0,
        s[@"listingsShippingFromCache"] ?: @0, s[@"listingsSkippedNoShipping"] ?: @0, s[@"listingsRewritten"] ?: @0];
    UIAlertController *a = [UIAlertController alertControllerWithTitle:@"Honest Vinted" message:msg
                                                        preferredStyle:UIAlertControllerStyleAlert];
    [a addAction:[UIAlertAction actionWithTitle:@"Copy report" style:UIAlertActionStyleDefault handler:^(UIAlertAction *x) {
        NSString *report = HVDiagReport(gStatsProvider ? gStatsProvider() : nil);
        UIPasteboard.generalPasteboard.string = report;
        NSURL *docs = [NSFileManager.defaultManager URLsForDirectory:NSDocumentDirectory inDomains:NSUserDomainMask].firstObject;
        [report writeToURL:[docs URLByAppendingPathComponent:@"HonestVinted-report.txt"] atomically:YES
                  encoding:NSUTF8StringEncoding error:nil];
    }]];
    [a addAction:[UIAlertAction actionWithTitle:@"Hide badge" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *x) {
        gBadgeWindow.hidden = YES;
    }]];
    [a addAction:[UIAlertAction actionWithTitle:@"Close" style:UIAlertActionStyleCancel handler:nil]];
    [HVTopController() presentViewController:a animated:YES completion:nil];
}

@end

static void HVShowBadge(void) {
    if (gBadgeWindow) return;
    UIWindowScene *scene = nil;
    for (UIScene *s in UIApplication.sharedApplication.connectedScenes) {
        if (![s isKindOfClass:[UIWindowScene class]]) continue;
        if (!scene || s.activationState == UISceneActivationStateForegroundActive) scene = (UIWindowScene *)s;
    }
    if (!scene) return;
    CGRect bounds = scene.coordinateSpace.bounds;
    UIWindow *w = [[UIWindow alloc] initWithWindowScene:scene];
    w.frame = CGRectMake(CGRectGetWidth(bounds) - 104, CGRectGetHeight(bounds) - 150, 96, 28);
    w.windowLevel = UIWindowLevelAlert + 1;
    w.rootViewController = [HVBadgeController new];
    w.hidden = NO;
    gBadgeWindow = w;
}

void HVDiagInstallOverlay(NSDictionary *_Nullable (^statsProvider)(void)) {
    HVDiagSetup();
    gStatsProvider = [statsProvider copy];
    if ([NSUserDefaults.standardUserDefaults boolForKey:@"HonestVintedHideBadge"]) return;
    static BOOL shown = NO;
    [NSNotificationCenter.defaultCenter
        addObserverForName:UIApplicationDidBecomeActiveNotification object:nil queue:NSOperationQueue.mainQueue
                usingBlock:^(NSNotification *note) {
        if (shown) return;
        shown = YES;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            HVShowBadge();
        });
    }];
}
