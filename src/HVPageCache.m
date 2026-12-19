#import "HVPageCache.h"
#import <TargetConditionals.h>
#import <CommonCrypto/CommonDigest.h>

// Keep private order responses separate from the price rewriter and its samples.
BOOL HVPageRequest(NSURLRequest *request) {
    NSURL *url = request.URL;
    if (![request.HTTPMethod isEqual:@"GET"] || ![url.scheme isEqual:@"https"] ||
        [request valueForHTTPHeaderField:@"Range"] || !url.host.length ||
        [NSUserDefaults.standardUserDefaults boolForKey:@"HVDisablePages"]) return NO;
    static NSRegularExpression *host, *route;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        host = [NSRegularExpression regularExpressionWithPattern:
            @"(^|[.])vinted[.](com|net|co[.]uk|[a-z]{2}|com[.]au)$" options:0 error:nil];
        route = [NSRegularExpression regularExpressionWithPattern:
            @"(^|/)(my_orders|orders?|purchases?|sales|transactions?|conversations?|msg_threads|"
             "bootstrap|startup|initialization|app_config|config|configuration|configurations|"
             "feature_flags|features|experiments|country_settings|countries|locales|"
             "profile|profiles|current_user|user_info|inbox|threads|order_management|"
             "order_tracking|order_summary|sold_items|bought_items|shipping|parcels?|"
             "home|homepage|feed|"
             "shipments|shipping_labels?|shipping_label_download|parcel_labels?|labels?|"
             "digital_labels?|qr_codes?|barcodes?|order_details|order_list|my_purchases)(/|[.]|$)"
             "|/items/[0-9]+/?$|/users/(current|me|[0-9]+)/?$" options:0 error:nil];
    });
    NSString *domain = url.host.lowercaseString;
    NSString *path = [url.path.lowercaseString stringByReplacingOccurrencesOfString:@"-" withString:@"_"] ?: @"";
    for (NSString *part in @[@"/payments", @"/checkout", @"/oauth", @"/wallet", @"/token", @"/escrow"])
        if ([path containsString:part]) return NO;
    return [host firstMatchInString:domain options:0 range:NSMakeRange(0,domain.length)] &&
           [route firstMatchInString:path options:0 range:NSMakeRange(0,path.length)];
}

BOOL HVPageOfflineError(NSError *error) {
    if (![error.domain isEqual:NSURLErrorDomain]) return NO;
    switch (error.code) {
        case NSURLErrorNotConnectedToInternet:
        case NSURLErrorNetworkConnectionLost:
        case NSURLErrorTimedOut:
        case NSURLErrorCannotFindHost:
        case NSURLErrorCannotConnectToHost:
        case NSURLErrorDNSLookupFailed:
        case NSURLErrorDataNotAllowed:
        case NSURLErrorInternationalRoamingOff: return YES;
        default: return NO;
    }
}

static NSURL *HVPageFolder(void) {
    NSURL *base = [NSFileManager.defaultManager URLsForDirectory:NSCachesDirectory inDomains:NSUserDomainMask].firstObject;
    return [base URLByAppendingPathComponent:@"HVPages-v1" isDirectory:YES];
}

// Never share a response between sessions or store credentials in filenames.
static NSURL *HVPageFile(NSURLRequest *request) {
    if (!HVPageRequest(request)) return nil;
    NSString *auth = [request valueForHTTPHeaderField:@"Authorization"];
    NSString *cookie = [request valueForHTTPHeaderField:@"Cookie"];
    // Ignore rotating analytics cookies. Keep actual session cookies in the key.
    NSMutableArray *identity = [NSMutableArray array];
    for (NSString *field in [cookie componentsSeparatedByString:@";"]) {
        NSString *value = [field stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
        for (NSString *prefix in @[@"access_token_web=", @"_vinted_session=", @"access_token="])
            if ([value hasPrefix:prefix] && value.length > prefix.length) [identity addObject:value];
    }
    if (!auth.length && !identity.count) {
        // Only explicitly public static metadata can be shared across sessions.
        NSString *path = request.URL.path;
        if (![path containsString:@"/public/"] ||
            ![@[@"countries", @"locales", @"configuration", @"config"] containsObject:path.lastPathComponent]) return nil;
    }
    cookie = [[identity sortedArrayUsingSelector:@selector(compare:)] componentsJoinedByString:@";"];
    NSArray *parts = @[request.URL.absoluteString, auth ?: @"", cookie ?: @"",
        [request valueForHTTPHeaderField:@"Accept"] ?: @"", [request valueForHTTPHeaderField:@"Accept-Language"] ?: @""];
    NSData *key = [NSJSONSerialization dataWithJSONObject:parts options:0 error:nil];
    unsigned char hash[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(key.bytes, (CC_LONG)key.length, hash);
    NSMutableString *name = [NSMutableString string];
    for (NSUInteger i = 0; i < sizeof hash; i++) [name appendFormat:@"%02x", hash[i]];
    return [HVPageFolder() URLByAppendingPathComponent:name];
}

static const NSTimeInterval lifetime = 7 * 86400;
void HVClearPages(void) {
    [NSFileManager.defaultManager removeItemAtURL:HVPageFolder() error:nil];
}

static void HVTrimPages(void) {
    NSArray *files = [NSFileManager.defaultManager contentsOfDirectoryAtURL:HVPageFolder()
        includingPropertiesForKeys:@[NSURLContentModificationDateKey, NSURLFileSizeKey]
        options:NSDirectoryEnumerationSkipsHiddenFiles error:nil];
    NSMutableArray *entries = [NSMutableArray array];
    for (NSURL *url in files) {
        NSDictionary *info = [url resourceValuesForKeys:@[NSURLContentModificationDateKey, NSURLFileSizeKey] error:nil];
        if (info[NSURLContentModificationDateKey] && info[NSURLFileSizeKey])
            [entries addObject:@{@"date":info[NSURLContentModificationDateKey], @"size":info[NSURLFileSizeKey], @"url":url}];
    }
    [entries sortUsingDescriptors:@[[NSSortDescriptor sortDescriptorWithKey:@"date" ascending:NO]]];
    NSUInteger bytes = 0;
    for (NSDictionary *entry in entries) {
        bytes += [entry[@"size"] unsignedIntegerValue];
        if (bytes > 64 * 1024 * 1024 || [entry[@"date"] timeIntervalSinceNow] < -lifetime)
            [NSFileManager.defaultManager removeItemAtURL:entry[@"url"] error:nil];
    }
}

BOOL HVStorePage(NSURLRequest *request, NSHTTPURLResponse *response, NSData *body) {
    NSURL *file = HVPageFile(request);
    if (!file || response.statusCode == 304 || response.statusCode >= 500) return NO;
    NSFileManager *fm = NSFileManager.defaultManager;
    [fm removeItemAtURL:file error:nil];
    if (response.statusCode != 200 || !body.length || body.length > 8 * 1024 * 1024) return NO;
    NSString *type = [response valueForHTTPHeaderField:@"Content-Type"];
    NSString *mime = response.MIMEType.lowercaseString;
    if (!type.length || !mime.length) return NO;
    if ([mime containsString:@"json"]) {
        id root = [NSJSONSerialization JSONObjectWithData:body options:0 error:nil];
        if (!root || ([root isKindOfClass:NSDictionary.class] && (root[@"error"] || root[@"errors"]))) return NO;
    } else if (![mime hasPrefix:@"image/"] && ![mime isEqual:@"application/pdf"]) return NO;
    if (![fm createDirectoryAtURL:HVPageFolder() withIntermediateDirectories:YES attributes:nil error:nil]) return NO;
    NSDictionary *page = @{@"date":NSDate.date, @"body":body, @"type":type};
    NSData *data = [NSPropertyListSerialization dataWithPropertyList:page format:NSPropertyListBinaryFormat_v1_0
        options:0 error:nil];
    NSDataWritingOptions options = NSDataWritingAtomic;
#if TARGET_OS_IOS
    options |= NSDataWritingFileProtectionComplete;
#endif
    if (![data writeToURL:file options:options error:nil]) return NO;
    HVTrimPages();
    return YES;
}

NSCachedURLResponse *HVReadPage(NSURLRequest *request) {
    NSURL *file = HVPageFile(request);
    if (!file) return nil;
    NSData *data = [NSData dataWithContentsOfURL:file];
    if (!data) return nil;
    NSDictionary *page = [NSPropertyListSerialization propertyListWithData:data options:0 format:nil error:nil];
    if (![page isKindOfClass:NSDictionary.class] || ![page[@"date"] isKindOfClass:NSDate.class] ||
        ![page[@"body"] isKindOfClass:NSData.class] || ![page[@"type"] isKindOfClass:NSString.class] ||
        [page[@"date"] timeIntervalSinceNow] < -lifetime) return nil;
    NSData *body = page[@"body"];
    NSHTTPURLResponse *http = [[NSHTTPURLResponse alloc] initWithURL:request.URL statusCode:200 HTTPVersion:@"HTTP/1.1"
        headerFields:@{@"Content-Type":page[@"type"], @"Content-Length":@(body.length).stringValue, @"Cache-Control":@"no-store"}];
    return [[NSCachedURLResponse alloc] initWithResponse:http data:body userInfo:nil storagePolicy:NSURLCacheStorageNotAllowed];
}


BOOL HVPageHasKey(NSURLRequest *request) {
    return HVPageFile(request) != nil;
}
