// HVRewriter.h
// Pure-Foundation JSON rewriter: replaces the price on every Vinted listing card
// with what you would actually pay at checkout right now:
//   item price (+ accepted offer if lower) + buyer protection + cheapest postage.

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface HVRewriter : NSObject

+ (instancetype)shared;

/// Parses `data` as JSON, rewrites listing prices and returns the re-serialised
/// JSON. Returns nil when the payload is not JSON or nothing was changed.
- (nullable NSData *)rewriteJSONData:(NSData *)data;

/// Walks an already-parsed JSON tree made of *mutable* containers and rewrites
/// it in place. Returns the number of listings rewritten.
- (NSUInteger)rewriteJSONObject:(id)object;

/// Forget every postage price remembered from earlier feed responses.
- (void)clearShippingCache;

@end

NS_ASSUME_NONNULL_END
