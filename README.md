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

## How it works

This is based on the decrypted Vinted 26.48.0 IPA in this repo's releases.

* The homepage feed (`SvcHomepageApi*`) and catalogue search (`SvcCatalogueApi*`) models have an optional `pricing` object per item:
  * `order_price`, `offer_price`
  * `buyer_protection.final_price`
  * `shipping.final_price`, plus `shipping.options{…}.final_price` for each delivery option (home, pick-up point, …)
* In practice the feed often leaves `pricing` out. For those items the dylib asks the pricing service itself, using the same call the app makes when you open an item: `GET /pricing/public/api/v1/items/{id}/services` on `api.edge.vinted.com`. That's at most 6 at a time, and the feed waits up to 5 s for the answers. If that call fails it falls back to `POST /pricing/public/api/v1/order/services` with the item's `order_value`. When you open an item yourself, the app's own pricing call is cached too. Lookups pause for 10 minutes after a 401/403/429, and stop for the session after 12 failures in a row. Set the `HonestVintedNoLookup` user default to turn lookups off.
* The feed card (`ItemBoxPriceDisplayConfiguration`) draws its price labels from the item's `price`, `discount`, `total_item_price` and `service_fee` fields.
* The dylib adds an `NSURLProtocol` to every non-background `URLSession` the app creates (hooked at `+[NSURLSession sessionWithConfiguration:…]`). That covers `URLSession.data(for:)`, completion-handler tasks and Ktor/KMP. The protocol only handles GET requests to Vinted API hosts. When a JSON response contains listing cards (objects with `price` or `pricing`, plus `item_box` or `content_source`; snake_case or camelCase keys), it:
  * works out `item + buyer protection + min(postage options)`
  * writes that total into the card's prices. It only changes amounts and never adds or removes JSON keys. How much it changes depends on the mode, which you can switch from the diagnostics alert (tap the badge):
    * **A · minimal** (default): `price`, `total_item_price` and `pricing.order_price`/`offer_price`/`total_price`/`original_asking_price`
    * **B · price only**: just `price` and `total_item_price`
    * **C · full**: A, plus zeroed `service_fee`, buyer-protection and postage fees, and nulled discounts
    * **off**: no rewriting

It uses only the Objective-C runtime (no Substrate or ElleKit), so it works with any injector.

## Build

GitHub Actions (`.github/workflows/build.yml`) runs on every push:

1. `make test`: logic tests for the rewriter on the macOS runner, using fixtures shaped like the real responses
2. `make dylib`: an arm64 iOS dylib (min iOS 15), ad-hoc signed
3. Uploads `HonestVinted.dylib` as the **HonestVinted-dylib** artifact. Pushing a `v*` tag also attaches it to a GitHub release.

To build locally on a Mac with Xcode: `make test && make dylib`. The output is `build/HonestVinted.dylib`.

## Install

1. Download `HonestVinted.dylib` from the latest Actions run (or a `v*` release).
2. Inject it into the decrypted Vinted IPA with Sideloadly ("Advanced options → Inject dylibs"), Feather, eSign or TrollFools, then install.

To turn it off without reinstalling, set the `HonestVintedDisabled` user default to `YES` in the app's domain (`lt.manodrabuziai.fr`).

## Sideload crash fix

A re-signed Vinted IPA crashes the moment it opens, even without this tweak. At launch the app calls `CKContainer.default().fetchUserRecordID(...)` (in `DeviceIdentifierProvider`, to fill the `X-ICloud-Identifier` header). A sideloaded build has no iCloud/CloudKit entitlement, so CloudKit raises `CKException` and the app dies.

The dylib now guards `+[CKContainer defaultContainer]` and `+containerWithIdentifier:`. If the binary isn't signed with the CloudKit entitlements (or CloudKit throws anyway), the app gets a stub container that answers "no iCloud account", and Vinted just sends no iCloud identifier. This part is always on, even with `HonestVintedDisabled`.

## Caveats

* "Cheapest postage" is the lowest `final_price` among the delivery options the server returns for your account and address. It doesn't include optional extras such as Item Verification or Electronics Verification.
* The prices come from Vinted's own feed data. Checkout can still differ if the seller changes the price, a bundle discount applies, and so on.
* Vinted changes its API often. If prices stop changing after an app update, the response shapes have probably moved; re-check the new IPA.
