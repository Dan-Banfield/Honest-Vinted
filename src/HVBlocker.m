// HVBlocker.m
//
// Hosts come from the SDKs bundled in Vinted 26.48.0 (strings in the app and its
// frameworks) and from hosts seen in on-device reports. Blocked requests fail as if
// the host didn't resolve, which is what DNS ad-blockers do and what SDKs expect.
//
// Never blocked, even if a rule below would match:
//   * Vinted itself (vinted.*, vintedapp.com, adj.st deep links)
//   * DataDome / Incognia: Vinted's anti-fraud checks; blocking them can break sign-in
//     or get the account flagged
//   * OneTrust: the consent screen
//   * graph.facebook.com except its app-event paths (Facebook login uses it)

#import "HVBlocker.h"

static BOOL HVHostMatches(NSString *host, NSArray<NSString *> *suffixes) {
    for (NSString *s in suffixes) {
        if ([host isEqualToString:s] || [host hasSuffix:[@"." stringByAppendingString:s]]) return YES;
    }
    return NO;
}

NSString *HVBlockCategory(NSURL *url, BOOL allowAds, BOOL allowTrackers) {
    NSString *host = url.host.lowercaseString;
    if (!host.length) return nil;

    static NSArray<NSString *> *never, *ads, *trackers, *trackerHostsExact;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        never = @[@"vinted.com", @"vinted.net", @"vinted.co.uk", @"vinted.fr", @"vinted.de", @"vinted.lt",
                  @"vintedapp.com", @"adj.st", @"datadome.co", @"captcha-delivery.com", @"incognia.com",
                  @"onetrust.com", @"onetrust.io", @"cookielaw.org"];
        ads = @[// AppLovin MAX (mediation) and its networks
                @"applovin.com", @"applvn.com", @"vungle.com", @"inmobi.com", @"mintegral.net", @"mintegral.com",
                @"rayjump.com", @"pubnative.net", @"verve.com", @"unityads.unity3d.com", @"fyber.com",
                @"moloco.com", @"liftoff.io", @"bidmachine.io", @"smaato.net", @"chartboost.com",
                @"ironsrc.mobi", @"criteo.com", @"amazon-adsystem.com", @"adnxs.com",
                // Google Mobile Ads
                @"doubleclick.net", @"googlesyndication.com", @"googleadservices.com", @"mobileads.google.com",
                // Rokt (offers shown after checkout)
                @"rokt.com"];
        trackers = @[@"mparticle.com", @"braze.eu", @"braze.com", @"appboy.com", @"fullstory.com",
                     @"adjust.com", @"adjust.io", @"app-measurement.com", @"app-analytics-services.com",
                     @"crashlytics.com"];
        trackerHostsExact = @[@"crashlyticsreports-pa.googleapis.com", @"firebaselogging-pa.googleapis.com",
                              @"ep1.facebook.com", @"ep2.facebook.com"];
    });

    if (HVHostMatches(host, never) || [host containsString:@"vinted"]) return nil;
    if (!allowAds && HVHostMatches(host, ads)) return @"ad";
    if (!allowTrackers) {
        if (HVHostMatches(host, trackers) || [trackerHostsExact containsObject:host]) return @"tracker";
        // Facebook app events (graph.facebook.com/<ver>/<app id>/activities etc.), not login.
        if ([host isEqualToString:@"graph.facebook.com"]) {
            NSString *path = url.path.lowercaseString ?: @"";
            if ([path hasSuffix:@"/activities"] || [path containsString:@"/custom_audience"] ||
                [path hasSuffix:@"/app_indexing_session"] || [path hasSuffix:@"/model_asset"] ||
                [path containsString:@"/aem_conversion_configs"]) return @"tracker";
        }
    }
    return nil;
}
