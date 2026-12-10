# Honest Vinted

An iOS dylib for the Vinted app. It changes the price on each listing in your feed to the full amount you'd pay if you checked out right now:

```
shown price = item price (or your accepted offer, if lower)
            + Buyer Protection fee
            + cheapest postage option
```

No more spotting a "steal" at £3 and finding it costs £6.50 at checkout.

## Where it applies

| Screen | Result |
|---|---|
| Homepage feed | Full total (item + Buyer Protection + cheapest postage) |
| Search / catalogue results | Full total |
| Favourites, member wardrobes, "more from this member", promoted closets | Full total *if that item was already seen in your feed or search* (its postage is remembered for the session); otherwise left as Vinted sent it |
| Item page, checkout, conversations | Unchanged, so you still see Vinted's real breakdown |

A card is only rewritten when the postage price is actually known. If a figure can't include postage, it's left alone rather than shown as a misleading "total".

## "total" label

The blue line's "incl." text comes from the translations the app downloads (`localisation-assets.vinted.com/bundles/ios/<lang>.json`, keys `item_box_buyer_protection_fee_includes_title` and its `_pro_` variant). The app caches those translations and only re-downloads them now and then, so the dylib changes the label on screen. `-[UILabel setText:]` / `-setAttributedText:` are wrapped, and only text that is exactly a price followed by "incl." (e.g. "£7.70 incl.") becomes "£7.70 total", and only when that price is a total the dylib wrote into a card. Any other "incl." price (rewriting turned off, postage unknown, a screen that isn't rewritten) still means item + buyer protection only, so it keeps saying "incl.". The translations download itself is passed through unchanged; its caching headers are stripped so a copy relabelled by an older build gets replaced. Other languages are left as they are. Set `HonestVintedKeepInclLabel` (or use the menu) to keep "incl."; it applies as cards redraw.

## Settings menu

Hold the **Home** tab for about half a second to open the full-screen **Honest Vinted** menu. Every feature has a switch there with an explanation:

* Prices: true checkout price, keep original price in grey, say "total" instead of "incl.", postage lookups, price-only mode
* Feed: hide promoted listings
* Privacy: block ads, block trackers
* Appearance: Liquid Glass design
* Sideloading fixes: stay signed in
* Diagnostics: show the badge (works in the normal build too), copy the report, clear the postage cache

Switches write the same user defaults listed below. Price and feed changes apply on the next feed refresh. Liquid Glass and "Stay signed in" apply after restarting the app.

Vinted's design system (BloomKit) is Swift-only, and creating its views from the dylib risks crashes. So the menu is UIKit styled with Vinted's own V-Inter typeface (from BloomKit.framework) and the app's teal accent, read from its tab bar.

## How it works

This is based on the decrypted Vinted 26.48.0 IPA in this repo's releases.

* The homepage feed (`SvcHomepageApi*`) and catalogue search (`SvcCatalogueApi*`) models have an optional `pricing` object per item:
  * `order_price`, `offer_price`
  * `buyer_protection.final_price`
  * `shipping.final_price`, plus `shipping.options{…}.final_price` for each delivery option (home, pick-up point, …)
* In practice the feed often leaves `pricing` out. For those items the dylib asks the pricing service itself, using the same call the app makes when you open an item: `GET /pricing/public/api/v1/items/{id}/services` on `api.edge.vinted.com`. That's at most 8 at a time and up to 150 per page, and the feed waits up to 6 s for the answers. Answers that arrive later still go into a cache, which is kept for 6 hours (across launches), so the next load shows them. Items that couldn't be looked up are retried on the next load. If that call fails it falls back to `POST /pricing/public/api/v1/order/services` with the item's `order_value`. When you open an item yourself, the app's own pricing call is cached too. Lookups pause for 2 minutes after a 401/403/429, and stop for the session after 12 error answers in a row (items without postage and lost connections don't count). Set the `HonestVintedNoLookup` user default to turn lookups off.
* The feed card (`ItemBoxPriceDisplayConfiguration`) draws its price labels from the item's `price`, `discount`, `total_item_price` and `service_fee` fields.
* The dylib adds an `NSURLProtocol` to every non-background `URLSession` the app creates (hooked at `+[NSURLSession sessionWithConfiguration:…]`). That covers `URLSession.data(for:)`, completion-handler tasks and Ktor/KMP. The protocol only handles GET requests to Vinted API hosts. When a JSON response contains listing cards (objects with `price` or `pricing`, plus `item_box` or `content_source`; snake_case or camelCase keys), it:
  * works out `item + buyer protection + min(postage options)`
  * writes that total into the card's prices. It only changes amounts and never adds or removes JSON keys. How much it changes depends on the mode, which you can switch from the diagnostics alert in the debug build (tap the badge):
    * **A · minimal** (default): the blue "incl." line (`total_item_price`, `pricing.total_price`) shows the total and the grey line keeps the item price. With `HonestVintedTotalEverywhere` (menu: "Keep original price in grey" off), the total also goes into `price` and `pricing.order_price`/`offer_price`/`original_asking_price`
    * **B · price only**: just `price` and `total_item_price`
    * **C · full**: A, plus zeroed `service_fee`, buyer-protection and postage fees, and nulled discounts
    * **off**: no rewriting

It uses only the Objective-C runtime (no Substrate or ElleKit), so it works with any injector.

## Build

GitHub Actions (`.github/workflows/build.yml`) runs on every push:

1. `make test`: logic tests for the rewriter on the macOS runner, using fixtures shaped like the real responses
2. `make dylib`: an arm64 iOS dylib (min iOS 15), ad-hoc signed
3. Uploads `HonestVinted.dylib` as the **HonestVinted-dylib** artifact. Pushing a `v*` tag also attaches it to a GitHub release.
4. Uploads `HonestVinted-debug.dylib` (**HonestVinted-debug-dylib**): the same build plus an on-screen "HV" badge. Tap it for diagnostics and the rewrite-mode switch; long-press to copy the full report. The normal build has no badge.

To build locally on a Mac with Xcode: `make test && make dylib`. The output is `build/HonestVinted.dylib`.

## Install

1. Download `HonestVinted.dylib` from the latest Actions run (or a `v*` release).
2. Inject it into the decrypted Vinted IPA with Sideloadly ("Advanced options → Inject dylibs"), Feather, eSign or TrollFools, then install.

To turn it off without reinstalling, set the `HonestVintedDisabled` user default to `YES` in the app's domain (`lt.manodrabuziai.fr`).

## Sideload crash fix

A re-signed Vinted IPA crashes the moment it opens, even without this tweak. At launch the app calls `CKContainer.default().fetchUserRecordID(...)` (in `DeviceIdentifierProvider`, to fill the `X-ICloud-Identifier` header). A sideloaded build has no iCloud/CloudKit entitlement, so CloudKit raises `CKException` and the app dies.

The dylib now guards `+[CKContainer defaultContainer]` and `+containerWithIdentifier:`. If the binary isn't signed with the CloudKit entitlements (or CloudKit throws anyway), the app gets a stub container that answers "no iCloud account", and Vinted just sends no iCloud identifier. This part is always on, even with `HonestVintedDisabled`.

## Sideload sign-out fix

A re-signed Vinted signs you out every time it launches. The app keeps its login tokens in the keychain under the access group `4Y2CNF6C99.com.vinted.keychain-group`, which belongs to Vinted's team. A re-signed app belongs to a different team, so iOS rejects every keychain call that names that group, and the tokens are never saved.

Inside the app's own binaries, the dylib redirects `SecItemAdd`, `SecItemCopyMatching`, `SecItemUpdate` and `SecItemDelete` (by rebinding their symbol pointers; system libraries are untouched). Any access group the app isn't entitled to is swapped for the first `keychain-access-groups` entry it is signed with, or dropped so iOS uses the app's default group. The app also keeps data in the app group `group.lt.vinted.vinted`, which a re-signed app can't use either. When iOS returns no container for a group, the dylib hands the app a folder inside its own container instead. You have to sign in once after installing; after that, the login is kept. This is always on; set `HonestVintedNoKeychainFix` to turn it off.

## Liquid Glass

Vinted's iOS 26 "Liquid Glass" design is rolled out per account with the remote flag `ios_liquid_glass_design_prod`. The app's Info.plist opts out (`UIDesignRequiresCompatibility = YES`), but Vinted swizzles `NSBundle` to answer that key with the inverse of the flag. It caches the flag in `NSUserDefaults.standard` under the flag's own name and reads it once at launch. The dylib sets that cached value to `YES` at every launch, before the app reads it, so the new design is always on (iOS 26 or later only). Set `HonestVintedNoLiquidGlass` to leave the flag alone.

## Ads, trackers and promoted listings

* **Ads are blocked.** That covers AppLovin and the ad networks it pulls in (Vungle, InMobi, Mintegral, Verve/PubNative, Unity, Fyber, …), Google Mobile Ads and Rokt. Their requests fail as if the host didn't exist, which is what DNS ad-blockers do.
* **Trackers are blocked:** mParticle, Braze, FullStory, Adjust, Firebase Analytics, Crashlytics, and Facebook app events (not Facebook login).
* **Never blocked:** Vinted itself, DataDome and Incognia (Vinted's anti-fraud checks; blocking them can break sign-in or flag the account), OneTrust (consent) and `adj.st` deep links.
* **Promoted listings are removed** from the home feed and search, and the promoted-wardrobes carousel is emptied. Favourites and members' wardrobes are left alone.
* Settings: `HonestVintedAllowAds`, `HonestVintedAllowTrackers`, `HonestVintedShowPromoted`. Blocking works on the requests that go through the app's own network sessions; ads inside web views aren't covered.
* Blocking Braze may also stop Vinted's marketing push notifications and in-app messages.

## Caveats

* "Cheapest postage" is the lowest `final_price` among the delivery options the server returns for your account and address. It doesn't include optional extras such as Item Verification or Electronics Verification.
* The prices come from Vinted's own feed data. Checkout can still differ if the seller changes the price, a bundle discount applies, and so on.
* Vinted changes its API often. If prices stop changing after an app update, the response shapes have probably moved; re-check the new IPA.
