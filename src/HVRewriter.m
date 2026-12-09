// HVRewriter.m
//
// Response shapes this targets (from the Swift models in Vinted 26.48.0):
//
//   Catalogue / search  (SvcCatalogueApiItemsResponse.items[])
//   Homepage feed       (SvcHomepageApiHomepageVerticalResponse.blocks[].entity(.items[]),
//                        SvcHomepageApiHomepageBlockResponse.items[])
//   Each listing:
//   {
//     "id": ..., "price": {"amount": "5.0", "currency_code": "GBP"},
//     "discount": {...}?, "service_fee": {...}?, "total_item_price": {...}?,
//     "content_source": "...", "item_box": {...},
//     "pricing": {
//       "order_price":       {"amount", "currency_code"},
//       "offer_price":       {...}?,
//       "original_asking_price": {...},
//       "total_price":       {...},
//       "buyer_protection":  {"final_price": {...}, "original_price": {...}, "discount": {...}?, ...}?,
//       "shipping":          {"final_price": {...}, "original_price": {...},
//                             "options": {"<key>": {"final_price": {...}, ...}}, ...}?,
//       "missing_data": false, ...
//     }
//   }
//
// Other listing grids (favourites, wardrobes, "more from this member", promoted
// closets) share the card fields but carry no postage data. For those the price
// is rewritten only if postage for that item id was already seen in a feed or
// search response.

#import "HVRewriter.h"

static NSString *const kHVMarkerKey = @"hv_total_applied";
static const NSUInteger kHVMaxDepth = 64;
static const NSUInteger kHVMaxCacheEntries = 20000;

#pragma mark - Small helpers

static NSDictionary *HVPosixLocale(void) {
    static NSDictionary *locale;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ locale = @{NSLocaleDecimalSeparator: @"."}; });
    return locale;
}

static BOOL HVIsDict(id v) { return [v isKindOfClass:[NSDictionary class]]; }

static NSDecimalNumber *HVDecimal(id v) {
    NSDecimalNumber *d = nil;
    if ([v isKindOfClass:[NSString class]]) {
        NSString *s = [(NSString *)v stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
        if (s.length == 0) return nil;
        d = [NSDecimalNumber decimalNumberWithString:s locale:HVPosixLocale()];
    } else if ([v isKindOfClass:[NSNumber class]]) {
        d = [NSDecimalNumber decimalNumberWithDecimal:[(NSNumber *)v decimalValue]];
    }
    if (!d || [d isEqualToNumber:[NSDecimalNumber notANumber]]) return nil;
    return d;
}

static NSString *HVString(id v) {
    if ([v isKindOfClass:[NSString class]]) return v;
    if ([v isKindOfClass:[NSNumber class]]) return [(NSNumber *)v stringValue];
    return nil;
}

/// Amount of a {"amount","currency_code"} object, only if it is in `currency`
/// (a nil currency on either side is treated as a match).
static NSDecimalNumber *HVMoney(id money, NSString *currency) {
    if (!HVIsDict(money)) return nil;
    NSString *code = HVString(money[@"currency_code"]);
    if (currency.length && code.length && ![code isEqualToString:currency]) return nil;
    return HVDecimal(money[@"amount"]);
}

static NSDecimalNumber *HVMin(NSDecimalNumber *a, NSDecimalNumber *b) {
    if (!a) return b;
    if (!b) return a;
    return [a compare:b] == NSOrderedDescending ? b : a;
}

static NSString *HVFormat(NSDecimalNumber *n) {
    static NSDecimalNumberHandler *handler;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        handler = [NSDecimalNumberHandler decimalNumberHandlerWithRoundingMode:NSRoundPlain
                                                                         scale:2
                                                              raiseOnExactness:NO
                                                               raiseOnOverflow:NO
                                                              raiseOnUnderflow:NO
                                                           raiseOnDivideByZero:NO];
    });
    NSDecimalNumber *r = [n decimalNumberByRoundingAccordingToBehavior:handler];
    return [r descriptionWithLocale:HVPosixLocale()];
}

/// Sets money[@"amount"] when `money` is a mutable dictionary.
static void HVSetAmount(id money, NSString *amount) {
    if ([money isKindOfClass:[NSMutableDictionary class]] && ((NSDictionary *)money)[@"amount"] != nil) {
        ((NSMutableDictionary *)money)[@"amount"] = amount;
    }
}

/// Zeroes a fee object (StandardFee / ShippingFeeV3 / ShippingOptionV3) so that
/// anything summing components in the app does not count it twice.
static void HVZeroFee(id fee) {
    if (![fee isKindOfClass:[NSMutableDictionary class]]) return;
    NSMutableDictionary *f = fee;
    HVSetAmount(f[@"final_price"], @"0.00");
    HVSetAmount(f[@"original_price"], @"0.00");
    [f removeObjectForKey:@"discount"];
    [f removeObjectForKey:@"discount_percentage"];
    [f removeObjectForKey:@"lowest_price_30_days"];
    id options = f[@"options"];
    if (HVIsDict(options)) {
        for (id opt in [(NSDictionary *)options allValues]) HVZeroFee(opt);
    } else if ([options isKindOfClass:[NSArray class]]) {
        for (id opt in (NSArray *)options) HVZeroFee(opt);
    }
}

/// Cheapest postage in a ShippingFeeV3 object: min(final_price, options[*].final_price).
static NSDecimalNumber *HVCheapestShipping(id shipping, NSString *currency) {
    if (!HVIsDict(shipping)) return nil;
    NSDecimalNumber *best = HVMoney(shipping[@"final_price"], currency);
    id options = shipping[@"options"];
    NSArray *values = nil;
    if (HVIsDict(options)) values = [(NSDictionary *)options allValues];
    else if ([options isKindOfClass:[NSArray class]]) values = options;
    for (id opt in values) {
        if (HVIsDict(opt)) best = HVMin(best, HVMoney(opt[@"final_price"], currency));
    }
    return best;
}

static BOOL HVLooksLikeListing(NSDictionary *d) {
    id price = d[@"price"];
    if (!HVIsDict(price) || ((NSDictionary *)price)[@"amount"] == nil) return NO;
    // Listing cards always carry one of these; item details / checkout do not.
    return d[@"item_box"] != nil || d[@"content_source"] != nil;
}

#pragma mark - HVRewriter

@implementation HVRewriter {
    NSMutableDictionary<NSString *, NSArray *> *_shippingCache; // id -> @[amount, currency]
    NSLock *_lock;
}

+ (instancetype)shared {
    static HVRewriter *shared;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ shared = [HVRewriter new]; });
    return shared;
}

- (instancetype)init {
    if ((self = [super init])) {
        _shippingCache = [NSMutableDictionary new];
        _lock = [NSLock new];
    }
    return self;
}

- (void)clearShippingCache {
    [_lock lock];
    [_shippingCache removeAllObjects];
    [_lock unlock];
}

- (void)rememberShipping:(NSDecimalNumber *)amount currency:(NSString *)currency forItem:(NSString *)itemId {
    if (!itemId.length || !amount) return;
    [_lock lock];
    if (_shippingCache.count >= kHVMaxCacheEntries) [_shippingCache removeAllObjects];
    _shippingCache[itemId] = @[amount, currency ?: @""];
    [_lock unlock];
}

- (NSDecimalNumber *)cachedShippingForItem:(NSString *)itemId currency:(NSString *)currency {
    if (!itemId.length) return nil;
    [_lock lock];
    NSArray *entry = _shippingCache[itemId];
    [_lock unlock];
    if (!entry) return nil;
    NSString *cachedCurrency = entry[1];
    if (currency.length && cachedCurrency.length && ![cachedCurrency isEqualToString:currency]) return nil;
    return entry[0];
}

- (nullable NSData *)rewriteJSONData:(NSData *)data {
    if (data.length < 2) return nil;
    const char first = ((const char *)data.bytes)[0];
    if (first != '{' && first != '[' && first != ' ' && first != '\n' && first != '\r' && first != '\t') return nil;

    NSError *error = nil;
    id root = [NSJSONSerialization JSONObjectWithData:data options:NSJSONReadingMutableContainers error:&error];
    if (!root || error) return nil;
    if ([self rewriteJSONObject:root] == 0) return nil;

    NSData *out = [NSJSONSerialization dataWithJSONObject:root options:0 error:&error];
    return error ? nil : out;
}

- (NSUInteger)rewriteJSONObject:(id)object {
    return [self walk:object depth:0];
}

- (NSUInteger)walk:(id)node depth:(NSUInteger)depth {
    if (depth > kHVMaxDepth) return 0;
    NSUInteger count = 0;
    if ([node isKindOfClass:[NSMutableDictionary class]]) {
        NSMutableDictionary *d = node;
        if (HVLooksLikeListing(d) && [self rewriteListing:d]) count++;
        for (id value in [d allValues]) {
            if ([value isKindOfClass:[NSDictionary class]] || [value isKindOfClass:[NSArray class]]) {
                count += [self walk:value depth:depth + 1];
            }
        }
    } else if ([node isKindOfClass:[NSArray class]]) {
        for (id value in (NSArray *)node) {
            if ([value isKindOfClass:[NSDictionary class]] || [value isKindOfClass:[NSArray class]]) {
                count += [self walk:value depth:depth + 1];
            }
        }
    }
    return count;
}

/// Returns YES if the listing was rewritten.
- (BOOL)rewriteListing:(NSMutableDictionary *)d {
    if (d[kHVMarkerKey] != nil) return NO;

    NSDictionary *price = d[@"price"];
    NSString *currency = HVString(price[@"currency_code"]);
    NSString *itemId = HVString(d[@"id"]);

    id pricingObj = d[@"pricing"];
    NSDictionary *pricing = HVIsDict(pricingObj) ? pricingObj : nil;
    BOOL pricingUsable = pricing && ![pricing[@"missing_data"] boolValue];

    // 1. Item price + buyer protection.
    NSDecimalNumber *itemAndProtection = nil;
    if (pricingUsable) {
        NSDecimalNumber *item = HVMoney(pricing[@"order_price"], currency);
        item = HVMin(item, HVMoney(pricing[@"offer_price"], currency));
        id bpObj = pricing[@"buyer_protection"];
        NSDecimalNumber *bp = HVIsDict(bpObj) ? HVMoney(((NSDictionary *)bpObj)[@"final_price"], currency) : nil;
        if (item && bp) itemAndProtection = [item decimalNumberByAdding:bp];
    }
    if (!itemAndProtection) {
        // total_item_price is the server's "incl. Buyer Protection" figure
        // (already discount-aware), which is what the card normally shows.
        itemAndProtection = HVMoney(d[@"total_item_price"], currency);
    }
    if (!itemAndProtection) {
        NSDecimalNumber *p = HVMoney(price, currency);
        NSDecimalNumber *fee = HVMoney(d[@"service_fee"], currency);
        if (p && fee) itemAndProtection = [p decimalNumberByAdding:fee];
    }
    if (!itemAndProtection) return NO;

    // 2. Cheapest postage.
    NSDecimalNumber *shipping = nil;
    if (pricingUsable) shipping = HVCheapestShipping(pricing[@"shipping"], currency);
    if (shipping) {
        [self rememberShipping:shipping currency:currency forItem:itemId];
    } else {
        shipping = [self cachedShippingForItem:itemId currency:currency];
    }
    // Without a known postage price the result would not be "what I pay",
    // so leave the card as Vinted sent it.
    if (!shipping) return NO;

    NSDecimalNumber *total = [itemAndProtection decimalNumberByAdding:shipping];
    NSString *amount = HVFormat(total);

    // 3. Write the total into every price the card can display; zero the
    //    separate fees so nothing is counted twice.
    HVSetAmount(d[@"price"], amount);
    HVSetAmount(d[@"total_item_price"], amount);
    HVSetAmount(d[@"service_fee"], @"0.00");
    [d removeObjectForKey:@"discount"];

    if ([pricingObj isKindOfClass:[NSMutableDictionary class]]) {
        NSMutableDictionary *p = pricingObj;
        HVSetAmount(p[@"order_price"], amount);
        HVSetAmount(p[@"original_asking_price"], amount);
        HVSetAmount(p[@"total_price"], amount);
        [p removeObjectForKey:@"offer_price"];
        HVZeroFee(p[@"buyer_protection"]);
        HVZeroFee(p[@"shipping"]);
    }

    d[kHVMarkerKey] = @YES;
    return YES;
}

@end
