# Honest Vinted: hand-off notes

State as of build `0dced4a` (branch `claude/inspiring-galileo-0636uz`). Read this before changing anything. The README is the user-facing description. This file covers what was learned, what was tried, and what is still open.

## Goal

An injectable iOS dylib for the Vinted app (bundle `lt.manodrabuziai.fr`, v26.48.0, build 30267) that replaces each listing's price in the feed with what you would actually pay at checkout:
**item price + buyer protection + cheapest postage option**.

The user sideloads the decrypted IPA from this repo's release `Decrypted-IPA` (asset `lt.manodrabuziai.fr-26.48.0-eeveedecrypter.ipa`) with **Feather** on iOS 27.2.1, with the dylib injected. Builds come from GitHub Actions.

## Status

| Area | Status | Evidence |
|---|---|---|
| Launch crash on sideload (CloudKit) | **Fixed, confirmed on device** | App opens; later reports came from running app |
| Feed prices rewritten (home, promoted closets, favourites, catalogue) | **Working, confirmed** ("Version A works!") | Reports: 45/45, 135/135, 155/155 rewritten |
| Postage lookup for items the feed sends without it | **Working, confirmed** | `itemServicesHTTP 200 ×119`, all with postage |
| Some catalogue-search cards not rewritten | **Fix pushed (4327b6f), not re-confirmed** | User said "works on some listings, not all" after searching |
| Normal build without on-screen badge | Done (efa9854) | `HonestVinted-dylib` artifact; badge only in `-debug` |
| Signed out on every launch | **Fix pushed (0dced4a), NOT yet confirmed** | See "Sign-out" below |
| iOS saved-password autofill | Can't be fixed | `webcredentials:` associated domains need Vinted's team ID |

## Repository layout

```
Makefile                    make test | make dylib | make dylib-debug
.github/workflows/build.yml macos-15: test, both dylibs, inspect, upload 2 artifacts, release on v* tags
src/Tweak.m                 NSURLProtocol + URLSession hooks + postage lookups + constructor
src/HVRewriter.{h,m}        pure-Foundation JSON rewriter (unit-tested on macOS host)
src/SideloadFixes.m         CloudKit guard (launch-crash fix)
src/KeychainFix.m           SecItem* rebinding (sign-out fix) + app-group container fallback
src/HVDiagnostics.{h,m}     counters, report text, badge + alert (debug build), persistent keychain log
tests/RewriterTests.m       71 checks, run by `make test` in CI
docs/HANDOFF.md             this file
```

Build flags: `-DHV_BUILD="<git short sha>"` (shown in reports). `-DHV_BADGE=0|1` turns the badge and the persistent debug log off or on. Frameworks: Foundation, UIKit, CoreGraphics (CGRect* functions; leaving it out broke the link once), Security. Ad-hoc signed. arm64, min iOS 15. Only the ObjC runtime is used (`method_setImplementation`, `imp_implementationWithBlock`), plus a hand-written fishhook-style symbol rebinder. No Substrate or ElleKit.

The constructor `HVInit` in Tweak.m runs, in order:
1. `HVInstallSideloadFixes()`
2. `HVInstallKeychainFix()` and `HVInstallAppGroupFix()`, in @try
3. Load the postage cache asynchronously
4. `[NSURLProtocol registerClass:]`
5. `HVHookSessionFactories()`
6. `HVDiagInstallOverlay()`, which returns at once when `HV_BADGE=0`

## User defaults (app domain)

| Key | Effect |
|---|---|
| `HonestVintedDisabled` | no price rewriting (also "off" mode in the debug alert) |
| `HonestVintedMode` | 0 = A minimal (default, the one that works), 1 = B price only, 2 = C full |
| `HonestVintedNoLookup` | no postage lookups (cache/feed data only) |
| `HonestVintedNoKeychainFix` | disables KeychainFix + app-group fallback |
| `HonestVintedHideBadge` | hides badge in debug build |
| `HonestVintedDebugLog`, `HonestVintedLaunchCount` | written by debug build (persistent keychain log) |

## Price feature: how it works

### Interception (Tweak.m)
- `HVURLProtocol` is added to every non-background URLSession config by hooking `+[NSURLSession sessionWithConfiguration:]` and `+sessionWithConfiguration:delegate:delegateQueue:`. The config is copied and the protocol prepended. Configs with an `identifier` are skipped because background sessions can't use custom protocols. `registerClass:` covers `sharedSession`.
  - Earlier versions swizzled `NSURLSessionConfiguration` getters. That was replaced because FullStory, AppLovin and MetricsTracker swizzle the same getters.
- `canInitWithRequest` accepts requests that are:
  - GET only;
  - to a host containing `vinted`, excluding `*.vinted.net`, `assets`, `static` and `images`;
  - on a path containing catalog/homepage/feed/items/wardrobe/favourite/promoted_closets/closet/search/vertical/block/recommend;
  - not on a skip list (checkout, payments, oauth, conversations, …).
- The request is re-issued on a private inner session. `gHVBuildingInnerConfig` is a thread-local flag that keeps our own sessions from being patched, and the request property `HonestVintedHandled` prevents recursion. The task's session `HTTPAdditionalHeaders` are merged in via KVC `session`.
- JSON 2xx responses are parsed mutable, then `HVLearnFromAppPricingCall` runs (it caches postage from the app's own `/pricing/public/api/v1/items/{id}/services` calls).
- `listingsMissingShippingIn:` lists items with no known postage. If any are missing, `HVFetchShipping` runs, then the rewrite. The rewritten response goes back on the client thread with Content-Encoding/Length fixed and cache storage disabled.

### Postage lookup (Tweak.m)
- **Primary (works):** `GET https://api.edge.vinted.com/pricing/public/api/v1/items/{id}/services`. The headers are the original feed request's headers minus content-*/if-*/range/accept-encoding/accept/host, with `Accept: application/json`. The host follows any app pricing call that is seen. Response shape: `{original_asking_amount, services:{buyer_protection:{final_price…}, shipping:{final_price, original_price, discount, options?…}, …}, total_amount}`. `HVFindPricing` finds the dict holding `shipping`.
- **Backup:** `POST /pricing/public/api/v1/order/services?calculate-30days-lowest-price=false` with body `{"item_ids":[id],"services":["all"],"order_value":{amount,currency_code}}`. Without `order_value` it returns 400 `"at least one of order value or seller order value must be provided"`. That bug made the first lookup version fail ×15.
- Limits: 8 lookups in flight (`HVLimited`), at most 150 per response, and the response waits up to 6 s. Late answers still fill the cache.
- Back-off and retries:
  - 401/403/429: 2 min.
  - 12 consecutive failures: off for the session.
  - Failed or blocked items are removed from `gHVFallbackTried` so they are retried.
  - If GET item-services has 0 successes and ≥5 failures, only the POST is used.
- Cache: in HVRewriter, keyed by item id, holding `[amount, currency, date]`. TTL 6 h. Saved to `Caches/HonestVinted-postage.plist` (throttled to every 10 s) and loaded at launch.
- DataDome (`geo.captcha-delivery.com`, `api-sdk.datadome.co`) is present. No captcha or 403 has been seen from the lookups so far. Don't push concurrency much higher.

### Rewriter (HVRewriter.m)
- **Listing detection** (`HVLooksLikeListing`):
  - a dict with `price.amount`, or `pricing.order_price`/`total_price` amount;
  - plus `item_box` or `content_source`;
  - and no `description` (which marks item details).
  - Keys are looked up in snake_case and then camelCase (`HVGet`, `HVCamel`). In practice every observed response is snake_case.
- **Total:**
  - Item part: `pricing.order_price` (or `offer_price` if lower) + `pricing.buyer_protection.final_price`. If that's missing, `total_item_price`; if that's missing too, `price + service_fee`.
  - Postage: min(`pricing.shipping.final_price`, `options[*].final_price`), else the cache. If postage is unknown, the card is left unchanged.
  - Money is used only when `currency_code` matches. Output is rounded to 2dp in POSIX format, e.g. "7.7".
- **Modes:**
  - **A minimal (default, works):** writes amounts only, into `price`, `total_item_price` and `pricing.{order_price, offer_price, original_asking_price, total_price}`.
  - B price only: just `price` and `total_item_price`.
  - C full: A plus zeroed fees and nulled discounts.
- **Never add or delete JSON keys.** Rewritten dicts are marked with an associated object, not a JSON key.
- `+skeletonOfJSON:maxLength:` makes the compact structural dumps used in reports.

### Real response shapes seen on device
- `api.edge.vinted.com/homepage/homepage?...`: items with `price`, `service_fee`, `total_item_price`, `item_box`, `content_source` and usually `pricing{order_price, buyer_protection, total_price, shipping:null, missing_data:0, …}`. **`pricing.shipping` is null in the feed**, which is why lookups are needed.
- `api.edge.vinted.com/vas-search/promoted_closets`: items with `price`, `service_fee`, `total_item_price`, `item_box` and no `pricing`.
- `core.vinted.com/api/v2/users/{id}/items/favourites`: older shape (`price`, `service_fee`, `total_item_price`, `item_box`, `user`…).
- Vinted UK was running free pick-up-point postage until 2026-12-31 (shipping `final_price` 0, discount 100% of 2.29). Many totals then equal the usual "incl." price, and that is correct.

## What did NOT work (and why)

1. **First build crashed at launch.** `DeviceIdentifierProvider` calls `CKContainer.default()` during didFinishLaunching for the `X-ICloud-Identifier` header, and CloudKit throws when there's no entitlement. The crash log showed Vinted+0x2c08c7c.
   - Fix in SideloadFixes.m: hook `+[CKContainer defaultContainer]` and `+containerWithIdentifier:`. Check entitlements via dlsym `SecTaskCopyValueForEntitlement`. Return `HVStubCKContainer` ("no account") when CloudKit is unusable. A failure flag sticks once any exception is caught, because CloudKit throws inside `dispatch_once`.
2. **Configuration-getter swizzles** clashed with other SDKs. Replaced with the session factory hooks.
3. **Badge tap did nothing.** Since iOS 15 a tapped window becomes key, so the alert was presented on nothing. Fix: `HVPassiveWindow` (`canBecomeKeyWindow` NO) and a dedicated alert window.
4. **Lookup v1** used the order/services POST without `order_value`, so every call returned 400.
5. **Homepage cards "not detected" (rewrote 0).** Fixed together with the lookup change (pricing-only/camelCase acceptance plus lookups). It is not known which part mattered; the observed homepage JSON is snake_case.
6. **Full rewrite hid the price entirely** (cards showed title/size but no price). That version zeroed fees, deleted keys (`discount`, `offer_price`, fee sub-keys) and added a `hv_total_applied` key. The exact trigger is unknown (decoder or display check). Mode A (amounts only) works. **Don't reintroduce key removal or added keys.**
7. **Catalogue search partly unrewritten.** Likely causes: the 60-items-per-response cap, the 5 s budget, and never retrying failed items. All were changed in 4327b6f. Not re-verified.
8. **Sign-out fixes, attempts 1–3** (see below).

## Sign-out on every launch: findings

- Original entitlements:
  - `keychain-access-groups = [4Y2CNF6C99.com.vinted.keychain-group]`
  - app group `group.lt.vinted.vinted`
  - App Attest (`appattest-environment production`), Sign in with Apple, iCloud/CloudKit
- After Feather re-signing, `SecTaskCopyValueForEntitlement("keychain-access-groups")` gives one usable entry, **`com.apple.token`**, after wildcards are filtered out.
- Keychain items seen in the persistent log (debug build). The `Vintedfr` item is the one that breaks:
  - `svc=VintedSessionStorage`: no group, sync=yes. Works; reads OK.
  - **`svc=Vintedfr`**: group `4Y2CNF6C99.com.vinted.keychain-group`, sync=yes. Probably the auth/session item.
  - `deviceIdentifierService`, `DeviceToken-lt.manodrabuziai.fr-<uuid>`, `lt.manodrabuziai.fr`, `com.vinted.keychain.security`: no group.
  - Firebase/Incognia items.
- KeychainFix history:
  1. efa9854: rebinding never ran. The bundle path compare failed on `/private/var` vs `/var`.
  2. 4327b6f: rebinding works (190 images scanned, 14 slots patched). But the group was swapped to `com.apple.token`, so add/update failed with -34018.
  3. 2dea691: retry without the group on -34018 made **writes succeed**. **Reads** were still swapped to `com.apple.token` and returned -25300 (not found). That isn't -34018, so there was no retry, and the app found no session, which is consistent with the sign-out.
  4. **0dced4a (current, unconfirmed):** `com.apple.token` and wildcards are excluded from the replacement list, so the group is simply dropped and the default group is used for read and write. -25300 on copy/update/delete is retried without the group.
- **How to verify:** install the debug build, sign in, kill the app, relaunch, then copy the report (long-press the badge). In the "keychain log" section, the new launch's `copy … svc=Vintedfr` line should be `copy 0`.
- **If the user is still signed out after that**, suspect the server side:
  - Signs: `POST api.vinted.com/tp/api/attestation_challenge` and `verify_attestation` (App Attest, which a re-signed app can't pass), and `POST core.vinted.com/oauth/token`.
  - Our protocol only sees GETs, so we have no status codes for these. Next step would be logging the status codes of those POSTs, e.g. via a `-[NSURLSession dataTaskWithRequest:completionHandler:]` hook or task metrics. Don't proxy their bodies through the protocol.
  - The CloudKit stub means `X-ICloud-Identifier` is absent, but that hasn't been linked to sign-outs.
- `HVInstallAppGroupFix` returns `Application Support/HonestVintedAppGroups/<id>` whenever `containerURLForSecurityApplicationGroupIdentifier:` returns nil. The counter `appGroupFallbacks` hasn't appeared in any report yet, so the app may not call it at launch.

## Diagnostics (debug build only)

- The badge "HV rewritten/seen" sits bottom-right: green when rewriting, orange when listings are seen but none rewritten.
  - Tap: summary alert, Copy report, mode switch, Hide badge.
  - Long-press: copies the full report.
- Report sections:
  - counters and buckets (`itemServicesHTTP`, `keychainErrors`, …);
  - rewriter stats;
  - persistent keychain log (L<n> = launch number, last 250 lines, repeats collapsed);
  - hosts seen;
  - handled responses;
  - accepted and not-intercepted requests (query names only);
  - samples: skeletons of pricing responses, of unrecognised large responses, and of up to 4 listing shapes.
- It never contains headers, cookies, tokens, keychain accounts or data.

## Environment notes for agents

- **GitHub:** only `gh api` REST works; GraphQL and `gh release/pr` are refused.
  - Download the IPA asset with `gh api -H 'Accept: application/octet-stream' repos/dan-banfield/honest-vinted/releases/assets/857372758 > vinted.ipa`.
  - Poll CI with `gh api "repos/dan-banfield/honest-vinted/actions/runs?branch=<branch>&per_page=1"`. Logs are at `actions/jobs/<id>/logs`.
- **No Apple toolchain or Foundation in the Linux container.** CI on macos-15 is the only compiler, so push and read the CI log. `-Werror` is on.
- Downloading the prebuilt `ipsw` binary was refused by the sandbox classifier, so custom Python Mach-O parsers were used instead. They lived in the session scratchpad and are **gone**; recreate as needed:
  - `__swift5_fieldmd` parser for Swift model field names and types. Key models: `SvcHomepageApi*`, `SvcCatalogueApi*`, `SvcPricingPublicApi*`, `ItemBoxPriceDisplay*`.
  - Swift small-string finder: strings ≤15 bytes are MOVZ/MOVK immediates, not in `__cstring`. Longer literals are referenced as `addr-0x20 | 0x8000000000000000`.
  - ADRP+ADD / BL xref finder, chained-fixup pointer finder, selref xrefs.
  - All Mach-Os in the IPA are already decrypted (cryptid 0). Entitlements are embedded as a plist in the main binary.
- A probe of Vinted's public web API got a 403 from bot protection. It was intentionally **not** worked around. Do the analysis from the IPA and on-device diagnostics instead.
- Commit trailer and branch rules come from the session system prompt. Don't open PRs unless asked.

## Suggested next steps

1. Get the user's result for 0dced4a (sign-out). If it's fixed, they should run the normal `HonestVinted-dylib`.
2. Confirm catalogue search is fully rewritten with 4327b6f+. If not, ask for a debug report taken right after a search and look at the `lookup N · rewrote M` lines and the 429 counts.
3. Optional: the price-breakdown sheet still shows the original fees on top of the new total in mode A. The user hasn't complained; leave it unless asked.
4. If Vinted updates the app, re-check the response shapes and the pricing endpoint path.
