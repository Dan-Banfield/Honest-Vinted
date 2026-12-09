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

* The homepage feed (`SvcHomepageApi*`) and catalogue search (`SvcCatalogueApi*`) responses include a `pricing` object for every item:
  * `order_price`, `offer_price`
  * `buyer_protection.final_price`
  * `shipping.final_price`, plus `shipping.options{…}.final_price` for each delivery option (home, pick-up point, …)
* The feed card (`ItemBoxPriceDisplayConfiguration`) draws its price labels from the item's `price`, `discount`, `total_item_price` and `service_fee` fields.
* The dylib adds an `NSURLProtocol` to every `URLSession` the app creates. That covers `URLSession.data(for:)`, completion-handler tasks and Ktor/KMP. The protocol only handles GET requests to Vinted API hosts. When a JSON response contains listing cards (objects with `price` plus `item_box` or `content_source`), it:
  * works out `item + buyer protection + min(postage options)`
  * writes that total into `price`, `total_item_price` and `pricing.order_price`/`total_price`/`original_asking_price`
  * zeroes `service_fee`, the buyer-protection fee and the postage fees, and removes `discount`, so the app can't add them on top a second time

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

## Caveats

* "Cheapest postage" is the lowest `final_price` among the delivery options the server returns for your account and address. It doesn't include optional extras such as Item Verification or Electronics Verification.
* The prices come from Vinted's own feed data. Checkout can still differ if the seller changes the price, a bundle discount applies, and so on.
* Vinted changes its API often. If prices stop changing after an app update, the response shapes have probably moved; re-check the new IPA.
