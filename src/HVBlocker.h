// HVBlocker.h — ad / tracker host blocking (pure Foundation, unit-tested).

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// @"ad", @"tracker" or nil (allowed). `allowAds` / `allowTrackers` turn a
/// category off. Vinted's own hosts and its fraud / consent services are never blocked.
NSString *_Nullable HVBlockCategory(NSURL *url, BOOL allowAds, BOOL allowTrackers);

NS_ASSUME_NONNULL_END
