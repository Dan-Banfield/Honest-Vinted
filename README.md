<div align="center">

<p>
  <img src="docs/media/logo.png" width="128" height="128" alt="Honest Vinted logo" />
</p>

<h1>Honest Vinted</h1>

<p><strong>True checkout prices, ad and tracker blocking, liquid-glass redesign and much more for the Vinted iOS app.</strong></p>

<p>An injected Objective-C library that can display the total price of an item including its cheapest shipping option before checking out, block ads & trackers, force the liquid-glass redesign and more!</p>

<p>
  <a href="https://github.com/Dan-Banfield/Honest-Vinted/actions/workflows/build.yml"><img src="https://github.com/Dan-Banfield/Honest-Vinted/actions/workflows/build.yml/badge.svg" alt="Build dylib" /></a>
  <img src="https://img.shields.io/badge/iOS-15.0%2B-007782" alt="iOS 15.0+" />
  <img src="https://img.shields.io/badge/arch-arm64-2C4A52" alt="arm64" />
  <img src="https://img.shields.io/badge/language-Objective--C-1C1C1E" alt="Objective-C" />
  <img src="https://img.shields.io/badge/runtime-no%20Substrate%20%2F%20ElleKit-1E7A4B" alt="No Substrate or ElleKit" />
</p>

<p>
  <img src="docs/media/menu-1.png" width="29%" alt="Honest Vinted settings menu showing the Prices switches" />
  &nbsp;&nbsp;
  <img src="docs/media/menu-2.png" width="29%" alt="Honest Vinted settings menu showing Feed, Privacy, and Liquid Glass switches" />
  &nbsp;&nbsp;
  <img src="docs/media/menu-3.png" width="29%" alt="Honest Vinted settings menu showing Sideloading fixes and Diagnostics controls" />
</p>

<p><sub>In-app settings screen on iOS 26 (hold the Home tab for 0.6 s to open).</sub></p>

</div>

## Download dylib

[Download `HonestVinted.dylib` (GitHub Actions artifact)](https://github.com/Dan-Banfield/Honest-Vinted/actions/runs/48595139097/artifacts/16426654294)

Unzip the archive to get `HonestVinted.dylib` (arm64, iOS 15.0+, ad-hoc signed, built from commit `96beb5a`). GitHub requires signing in to download workflow artifacts, and this artifact expires on 10 March 2027. For a newer build, or the `HonestVinted-debug-dylib` build with the floating `HV` pill enabled by default and persistent keychain logs, download from the latest [Build dylib](https://github.com/Dan-Banfield/Honest-Vinted/actions/workflows/build.yml) run.

## Why I built Honest Vinted

Scrolling through Vinted makes cheap listings look far better than they are at checkout. An item tagged at £3 routinely comes to £6.50 once Buyer Protection and the lowest delivery fee get added, so comparing listings means tapping into each one individually and doing mental arithmetic.

Honest Vinted injects directly into the iOS app as a single dynamic library (`HonestVinted.dylib`). Before a feed page reaches the screen, it takes the seller's price (or your accepted offer when lower), adds Buyer Protection and the cheapest postage returned for your account and delivery address, and updates the card in place. When Vinted omits postage from the feed payload, the library fetches it using Vinted's own pricing service and saves the result locally for six hours. If postage cannot be confirmed for an item, that card is left alone so you never see an incomplete figure pretending to be a total.

Re-signing Vinted with a personal Apple ID also triggers two failures that have nothing to do with pricing: the app crashes immediately on launch without iCloud entitlements, and it signs you out on every restart because iOS blocks access to Vinted's original keychain group. Both fixes live inside the same library, with no dependency on Substrate or ElleKit, so it works with Sideloadly, Feather, eSign, TrollFools, or a jailbreak loader. On top of that, I added switches to hide promoted items, block ad and tracking networks, and turn on Vinted's iOS 26 Liquid Glass design.

## What changes inside the app

### 1. Checkout totals on listing cards

Every rewritten card shows:

```text
shown price = item price (or your accepted offer, if lower)
            + Buyer Protection fee
            + cheapest postage option
```

By default, the grey line keeps the seller's original asking price and the blue line below switches to the full checkout total. Turning off "Keep original price in grey" puts the total on both lines.

| Screen | Behaviour |
| --- | --- |
| Homepage feed, search, catalogue results | Shows the full total using inline pricing, the 6-hour disk cache, or an on-demand postage lookup |
| Favourites, member wardrobes, recommendations | Shows the full total from the cache or an on-demand lookup; when lookups are disabled, only items cached within the last 6 hours change |
| Promoted wardrobes row | Emptied by default; if "Hide promoted listings" is turned off, items follow the cached-or-lookup rule above |
| Item page, checkout, conversations | Unchanged so Vinted's own price breakdown stays visible; opening an item page also caches its postage quote |

When the blue line matches a total written into a card, `incl.` is replaced on screen with `total` (for example, `£7.70 incl.` becomes `£7.70 total`). Any other `incl.` price, such as a card with unknown postage or a screen outside the feed, still excludes delivery and keeps `incl.`. Non-English labels that do not use `incl` or `incl.` are left untouched.

"Cheapest postage" is the lowest `final_price` among the delivery options returned for your account and address, excluding optional add-ons like Item Verification or Electronics Verification. Checkout can still differ when a seller edits a price or a bundle discount applies. Tested against Vinted 26.48.0; if an app update changes response fields, unrecognised cards fall back to Vinted's original prices.

### 2. Quieter feeds, blocked SDKs, and Liquid Glass

Promoted listing cards are dropped from the homepage feed and search results before postage lookups run, leaving favourites and member wardrobes untouched.

Ad traffic fails as an unreachable host for AppLovin MAX and its partner networks (including Vungle, InMobi, Mintegral, Verve/PubNative, Unity Ads, Fyber, Moloco, Liftoff, BidMachine, Smaato, Chartboost, ironSource, Criteo, Amazon Ad System, and AppNexus; full suffix list in [src/HVBlocker.m](src/HVBlocker.m)), Google Mobile Ads (`doubleclick.net`, `googlesyndication.com`, `googleadservices.com`, `mobileads.google.com`), and Rokt. Tracking traffic is blocked for mParticle, Braze (which may also mute Vinted's marketing push notifications and in-app messages), FullStory, Adjust, Firebase Analytics, Crashlytics, and Facebook app-event endpoints while leaving Facebook login open.

Vinted's own hosts, DataDome (`datadome.co`, `captcha-delivery.com`), Incognia, OneTrust (`onetrust.com`, `onetrust.io`, `cookielaw.org`), and `adj.st` deep links are allowlisted so anti-fraud checks, consent prompts, and universal links keep working. Filtering applies only to Vinted's `URLSession` traffic; requests made inside web views are not filtered. On iOS 26 and later, the Liquid Glass toggle turns on Vinted's updated interface even on accounts outside the rollout.

### 3. In-app menu, sideload fixes, and diagnostics

Holding the Home tab for 0.6 seconds opens the full-screen menu pictured at the top of the page. Vinted's BloomKit design system is Swift-only, so invoking its views from Objective-C risks runtime crashes. The menu is plain UIKit using Vinted's `V-Inter` font loaded from `BloomKit.framework` and the teal tint read from the tab bar (falling back to `#007782`), so it picks up the grouped Liquid Glass look on iOS 26 automatically.

Price and feed changes take effect the next time you pull to refresh. Turning Liquid Glass or "Stay signed in" on or off applies after restarting Vinted. The Diagnostics section lets you show the floating `HV` counter badge in release builds as well as debug builds, copy a plain-text report to the clipboard, or clear the stored postage cache. Tapping the badge shows live counts and cycles rewrite modes (`A · minimal`, `B · price only`, `C · full`, `off`); holding it copies the full report and saves a copy to `Documents/HonestVinted-report.txt`.

The iCloud crash guard stays active even when price rewriting is turned off. Keychain and app-group redirection stays on by default so you only need to sign in once after installing a re-signed build.

## Under the hood

<p align="center">
  <img src="docs/media/architecture.png" width="100%" alt="Honest Vinted runtime architecture showing URLSession interception, ad/tracker blocking, bounded postage lookup, in-place JSON rewriting, launch sideload hooks, UIKit menu, diagnostics, and UILabel relabelling" />
</p>

1. Runtime-only network interception ([src/Tweak.m](src/Tweak.m), [src/HVBlocker.m](src/HVBlocker.m)). An `__attribute__((constructor))` function installs `HVURLProtocol` using `objc/runtime.h` alone: `registerClass:` covers `NSURLSession.sharedSession`, while replacements on `+[NSURLSession sessionWithConfiguration:]` and `+[NSURLSession sessionWithConfiguration:delegate:delegateQueue:]` prepend the protocol to every non-background session (configs with an `identifier` are skipped). A thread-local flag and the `HonestVintedHandled` request property keep the library's own inner sessions out of the loop, covering `async/await` calls, completion-handler tasks, and Ktor/KMP sessions together. Blocked ad and tracker URLs immediately return `NSURLErrorCannotFindHost`. Checkout, chat, payment, OAuth, and image-CDN paths bypass the protocol, while `localisation-assets.vinted.*` JSON downloads pass through verbatim with `If-None-Match` and `If-Modified-Since` stripped so any copy cached after modification by an older build gets refreshed.

2. Schema-preserving JSON rewriting and offer arithmetic ([src/HVRewriter.m](src/HVRewriter.m)). Cards are matched structurally: a dictionary containing a monetary amount under `price`, `pricing.order_price`, or `pricing.total_price`, paired with `item_box` or `content_source`, and carrying no `description` key (excluding detail DTOs). Every key lookup checks both `snake_case` and a cached `camelCase` form. Sums run in `NSDecimalNumber` with POSIX decimal parsing and `NSRoundPlain` rounding to two decimal places; `missing_data` blocks and mismatched currencies are skipped. When an accepted `offer_price` is lower than `order_price`, Vinted still computes `buyer_protection.final_price` from the asking price, so the rewriter prefers a server-supplied `pricing.total_price` or `total_item_price` falling strictly above `offer_price` and at or below `offer_price + buyer_protection`, using that sum as an upper bound when neither matches. Only `amount` strings change in place without adding or deleting dictionary keys, and rewritten objects are marked via `objc_setAssociatedObject` so repeated passes are no-ops. Mode `0` (`A · minimal`, default) rewrites `total_item_price` and `pricing.total_price` (plus item-price fields when `HonestVintedTotalEverywhere` is set); mode `1` (`B · price only`) restricts edits to top-level `total_item_price` (and `price` when `HonestVintedTotalEverywhere` is set), leaving `pricing` untouched; mode `2` (`C · full`) extends minimal mode by zeroing `service_fee`, `buyer_protection`, and `shipping` option amounts and setting discount fields (plus `pricing.offer_price` when `HonestVintedTotalEverywhere` is set) to `null`.

3. Bounded postage lookups with disk persistence ([src/Tweak.m](src/Tweak.m), [src/HVRewriter.m](src/HVRewriter.m)). Promoted rows are removed first so lookups are never issued for hidden items. For remaining cards lacking inline or cached postage, `fallbackSession` (4-second request timeout) calls `GET /pricing/public/api/v1/items/{id}/services` on `api.edge.vinted.com`, updating the host automatically whenever Vinted makes its own item-page pricing call. On an HTTP error status it retries with `POST /pricing/public/api/v1/order/services?calculate-30days-lowest-price=false` and the item's `order_value`; after 5 HTTP failures on the GET endpoint with zero successes it moves straight to the POST fallback. Requests run at most 8 in flight and 150 per response, holding a feed response for at most 6 seconds while slower lookups continue finishing into the cache. Receiving `401`, `403`, or `429` pauses lookups for 2 minutes, and 12 consecutive server error or blocked responses stop lookups for the current launch (items with no postage and transport errors are not counted). Cached postage expires after 6 hours, caps at 20,000 entries, and flushes atomically to `Caches/HonestVinted-postage.plist` at most once every 10 seconds.

4. Verified on-screen relabelling ([src/HVLabels.m](src/HVLabels.m), [src/HVRewriter.m](src/HVRewriter.m)). Because the app keeps cached translation bundles across sessions, mutating downloaded JSON can leave stale `total` text next to prices that lack postage. Wrapping `-[UILabel setText:]` and `-[UILabel setAttributedText:]` preserves text attributes, matches standalone `<price> incl.` strings (including `.` or `,` decimal separators, thousands grouping, currency codes, and trailing `U+FFFC` attachment characters for the info icon), and substitutes `total` only when the parsed amount appears in the rewriter's `_shownTotals` set (capped at 20,000 entries).

5. Entitlement-free sideload fixes and launch flag override ([src/SideloadFixes.m](src/SideloadFixes.m), [src/KeychainFix.m](src/KeychainFix.m), [src/Tweak.m](src/Tweak.m)). `HVInstallSideloadFixes` inspects `com.apple.developer.icloud-services` and `com.apple.developer.icloud-container-identifiers` via dynamically resolved `SecTaskCopyValueForEntitlement` calls and wraps `+[CKContainer defaultContainer]` and `+containerWithIdentifier:`. When entitlements are absent or CloudKit throws `CKException`, a sticky flag routes all later calls to `HVStubCKContainer` so execution never re-enters a failed `dispatch_once`. At the start of `HVInit`, `ios_liquid_glass_design_prod` is also set to `YES` in `NSUserDefaults.standard` before Vinted reads its cached override for `UIDesignRequiresCompatibility`.

   For login persistence, `_dyld_register_func_for_add_image` scans only Mach-O binaries inside the main app bundle, remaps pages with `vm_protect`, and rebinds `S_LAZY_SYMBOL_POINTERS` and `S_NON_LAZY_SYMBOL_POINTERS` entries across `__DATA`, `__DATA_CONST`, and `__AUTH_CONST` for `SecItemAdd`, `SecItemCopyMatching`, `SecItemUpdate`, and `SecItemDelete`. Unentitled access groups (such as `4Y2CNF6C99.com.vinted.keychain-group`) are replaced with the binary's first concrete `keychain-access-groups` entry (skipping wildcards and `com.apple.token`) or removed for the default group; calls returning `errSecMissingEntitlement` (`-34018`) retry without the group and then without `kSecAttrSynchronizable`, while non-add reads returning `errSecItemNotFound` retry once without the group. When `-[NSFileManager containerURLForSecurityApplicationGroupIdentifier:]` returns `nil`, the hook falls back to `Application Support/HonestVintedAppGroups/<groupId>`.

`HVRewriter` and `HVBlocker` link only Foundation, so GitHub Actions builds and runs [tests/RewriterTests.m](tests/RewriterTests.m) directly on `macos-15` (Xcode 16.4) on every push and pull request. On commit `8779efa`, the suite passed with 119 checks and 0 failures across 20 test functions covering catalogue responses, accepted offers, homepage verticals, `camelCase` keys, pricing-only cards, cache persistence and staleness, promoted filtering, host suffix matching, and `incl.` relabelling. Reports built by [src/HVDiagnostics.m](src/HVDiagnostics.m) strip query-string values and omit request headers, cookies, auth tokens, and keychain contents; debug builds (`HV_BADGE=1`) also store up to 250 deduplicated keychain status lines across launches.

## Quick start

Building locally requires macOS with Xcode and the iPhoneOS SDK installed:

```sh
git clone https://github.com/Dan-Banfield/Honest-Vinted.git
cd Honest-Vinted
make test && make dylib
```

This writes an ad-hoc signed `arm64` library targeting iOS 15.0+ to `build/HonestVinted.dylib`.

To install on a device:

1. Grab `HonestVinted.dylib` from the [Download dylib](#download-dylib) section (unzipped) or from your local `build/` folder.
2. Inject the dylib into your own decrypted Vinted IPA using Sideloadly (Advanced options, Inject dylibs), Feather, eSign, or TrollFools, then re-sign and install.
3. Sign in once after installing so tokens are stored under your app's keychain group.

## Commands

| Command | Output / effect |
| --- | --- |
| `make dylib` | Default target; builds ad-hoc signed `build/HonestVinted.dylib` (`-DHV_BADGE=0`) |
| `make dylib-debug` | Builds ad-hoc signed `build/HonestVinted-debug.dylib` (`-DHV_BADGE=1`) |
| `make test` | Compiles and runs `build/rewriter-tests` on macOS against `HVRewriter.m` and `HVBlocker.m` |
| `make clean` | Removes `build/` |

CI builds both dylib targets on every push and pull request via [.github/workflows/build.yml](.github/workflows/build.yml). Pushing a `v*` tag attaches `build/HonestVinted.dylib` to a GitHub release using the built-in `GITHUB_TOKEN`; no extra repository secrets or environment variables are needed.

Standalone Python 3 scripts for inspecting an `arm64` thin Mach-O binary (Swift `__swift5_fieldmd` layouts, ObjC selector cross-references, indirect stubs, Swift small strings, chained-fixup rebase pointers, and `cryptid` checks) live under `tools/re/`. Run them with `python3 -I tools/re/<script>.py ...`; see [tools/re/README.md](tools/re/README.md) for per-script arguments.

## Configuration

Every switch in the in-app menu reads and writes `NSUserDefaults` under Vinted's bundle domain (`lt.manodrabuziai.fr`). You can also toggle them externally, for example:

```sh
defaults write lt.manodrabuziai.fr HonestVintedDisabled -bool YES
```

| Key | Type | Default | Effect when changed |
| --- | --- | --- | --- |
| `HonestVintedDisabled` | `BOOL` | `NO` | Disables price rewriting and `total` relabelling (the CloudKit fix stays on) |
| `HonestVintedTotalEverywhere` | `BOOL` | `NO` | Places the checkout total on both the grey item line and the blue line |
| `HonestVintedKeepInclLabel` | `BOOL` | `NO` | Keeps `incl.` instead of relabelling rewritten totals to `total` |
| `HonestVintedNoLookup` | `BOOL` | `NO` | Turns off on-demand postage lookups; uses inline and cached postage only |
| `HonestVintedMode` | `NSInteger` | `0` | Rewrite mode: `0` minimal, `1` price only, `2` full |
| `HonestVintedShowPromoted` | `BOOL` | `NO` | Keeps promoted feed cards and the promoted wardrobes row |
| `HonestVintedAllowAds` | `BOOL` | `NO` | Allows requests to blocked ad-network hosts |
| `HonestVintedAllowTrackers` | `BOOL` | `NO` | Allows requests to blocked analytics and tracking hosts |
| `HonestVintedNoLiquidGlass` | `BOOL` | `NO` | Stops forcing `ios_liquid_glass_design_prod` to `YES` at launch (restart required) |
| `HonestVintedNoKeychainFix` | `BOOL` | `NO` | Disables keychain pointer rebinding and app-group fallback (restart required) |
| `HonestVintedShowBadge` | `BOOL` | `NO` | Shows the floating `HV` badge in release builds (`HV_BADGE=0`) |
| `HonestVintedHideBadge` | `BOOL` | `NO` | Hides the floating `HV` badge in debug builds (`HV_BADGE=1`) |

## Repository tree

```text
.
├── .github/workflows/build.yml   # macOS CI: host tests, release/debug arm64 builds, tag releases
├── Makefile                      # arm64 iOS dylib and macOS host test targets
├── docs/media/
│   ├── logo.png                  # Project icon
│   ├── architecture.png          # Runtime pipeline and hook overview
│   ├── menu-1.png                # Settings menu: Prices
│   ├── menu-2.png                # Settings menu: Feed, Privacy, Appearance
│   └── menu-3.png                # Settings menu: Sideloading fixes, Diagnostics
├── src/
│   ├── Tweak.m                   # Constructor entry point, URLSession hooks, lookup scheduler
│   ├── HVRewriter.h              # Public interface for JSON rewriting and postage cache
│   ├── HVRewriter.m              # Card matching, decimal totals, offer handling, promoted filter
│   ├── HVBlocker.h               # Host-classification declaration
│   ├── HVBlocker.m               # Ad/tracker suffix lists and allowlist
│   ├── HVLabels.m                # UILabel setText: / setAttributedText: relabelling
│   ├── HVMenu.m                  # Long-press Home tab UIKit settings screen
│   ├── HVDiagnostics.h           # Diagnostics counters and overlay declarations
│   ├── HVDiagnostics.m           # Floating passive-window pill and sanitised report builder
│   ├── KeychainFix.m             # App-bundle Mach-O SecItem* rebinding and app-group fallback
│   └── SideloadFixes.m           # Entitlement check and HVStubCKContainer launch guard
├── tests/
│   └── RewriterTests.m           # 20 macOS unit tests (119 checks) for HVRewriter and HVBlocker
└── tools/re/                     # 10 stdlib-only Python 3 Mach-O inspection scripts + README
```

## Credits

Built by [Dan Banfield](https://github.com/Dan-Banfield).
