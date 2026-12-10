// HVRewriter.h
// Pure-Foundation JSON rewriter: replaces the price on every Vinted listing card
// with what you would actually pay at checkout right now:
//   item price (+ accepted offer if lower) + buyer protection + cheapest postage.

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// How much of a listing is changed.
typedef NS_ENUM(NSInteger, HVRewriteMode) {
    /// Only amounts: price, total_item_price and pricing.order/offer/total/original_asking price.
    HVRewriteModeMinimal = 0,
    /// Only the top-level price and total_item_price amounts.
    HVRewriteModePriceOnly = 1,
    /// Minimal, plus zeroed fees (service fee, buyer protection, postage) and nulled discounts.
    HVRewriteModeFull = 2,
};

@interface HVRewriter : NSObject

+ (instancetype)shared;

/// Default HVRewriteModeMinimal.
@property (atomic, assign) HVRewriteMode mode;

/// YES (default): the card's grey line keeps the original item price (`price`,
/// `pricing.order_price`/`offer_price`/`original_asking_price`) and only the blue
/// "incl." line (`total_item_price`, `pricing.total_price`) shows the total.
/// NO: the total goes into both.
@property (atomic, assign) BOOL keepItemPrice;

/// How long a looked-up postage price is trusted (default 6 h).
@property (atomic, assign) NSTimeInterval cacheMaxAge;

/// Persist the postage cache between launches (entries older than cacheMaxAge are dropped).
- (void)loadShippingCacheFromURL:(NSURL *)url;
- (void)saveShippingCacheToURL:(NSURL *)url;

/// Parses `data` as JSON, rewrites listing prices and returns the re-serialised
/// JSON. Returns nil when the payload is not JSON or nothing was changed.
- (nullable NSData *)rewriteJSONData:(NSData *)data;

/// Walks an already-parsed JSON tree made of *mutable* containers and rewrites
/// it in place. Returns the number of listings rewritten.
- (NSUInteger)rewriteJSONObject:(id)object;

/// Forget every postage price remembered from earlier feed responses.
- (void)clearShippingCache;

#pragma mark Two-step use (lets the caller fetch missing postage in between)

/// Parses JSON into mutable containers; nil if not JSON.
- (nullable id)mutableJSONFromData:(NSData *)data;

/// Ids of listing cards in `root` whose postage is unknown (no usable
/// pricing.shipping and nothing cached). Each entry: @{@"id": NSString, @"rawId": id,
/// @"orderValue": @{@"amount", @"currency_code"} (when known)}.
- (NSArray<NSDictionary *> *)listingsMissingShippingIn:(id)root;

/// Takes a response of the pricing service (an ItemPricing object, possibly
/// wrapped) for `itemId` and caches its cheapest postage. Returns YES if found.
- (BOOL)rememberPricingResponse:(id)json forItem:(NSString *)itemId;

/// Removes promoted listing cards (`"promoted": true/1`) from every array in `root`,
/// including homepage layout blocks whose `entity` is a promoted card. Returns how
/// many were removed.
- (NSUInteger)dropPromotedListingsIn:(id)root;

/// Empties every top-level array of objects in `root` (keys and pagination kept).
/// Used for the promoted-wardrobes carousel. Returns how many elements were removed.
- (NSUInteger)emptyTopLevelArraysIn:(id)root;

/// In a translations bundle, changes "incl." to "total" in the feed card's
/// "<price> incl." strings (item_box_buyer_protection_fee[_pro]_includes_title).
/// Placeholders are kept. Returns how many strings changed.
- (NSUInteger)relabelInclIn:(id)root;

/// For on-screen text shaped like "<price> incl." (e.g. "£7.70 incl.", optionally
/// followed by spaces or an attachment character for the ⓘ icon): the range of
/// "incl."/"incl". {NSNotFound, 0} for anything else.
+ (NSRange)inclRangeInPriceText:(NSString *)text;

/// Compact structure of a JSON value (keys, first array element, short values).
+ (NSString *)skeletonOfJSON:(id)json maxLength:(NSUInteger)maxLength;

/// Counters for diagnostics (listings seen / with pricing / rewritten ...).
- (NSDictionary<NSString *, id> *)statsSnapshot;

@end

NS_ASSUME_NONNULL_END
