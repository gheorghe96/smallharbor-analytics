# Smallharbor Purchases: design (draft v1)

Goal: an app developer adds the SDK and gets subscriptions working without RevenueCat. The SDK shows
the products, runs the purchase, and answers `isEntitled("pro")`. The backend validates every purchase
and keeps the answer current when the user renews, cancels, is refunded, or expires.

Status: migrations 0012 and the `sdk` function (iOS) are live; the dashboard Products screen is live. Android validation (migration 0013, `sdk` function update), the Kotlin `Store` module and the JS/Expo `Store` module are written and tested locally. It extends what already exists (tracking SDKs,
`analytics_subscriptions`, Apple and Play notification functions); it does not replace it.

## 1. Scope

In v1:
- Auto-renewable subscriptions and non-consumable "lifetime" purchases.
- iOS first (StoreKit 2), then Android (Play Billing), then JS/Expo.
- Offerings and entitlements configured in the dashboard.
- `isEntitled`, purchase, restore, login/logout, live updates.

Not in v1 (consumables, promo codes, offer codes, win-back offers, paywall builder, web billing,
Stripe, Amazon, experiments). They fit the same model later.

## 2. Concepts

| Concept | Meaning | Example |
|---|---|---|
| Product | A store product id on one store | `pro_yearly` (App Store), `pro_yearly` (Play) |
| Entitlement | What the user gets, app-defined | `pro` |
| Offering | A named set of packages shown on a paywall | `default` |
| Package | A slot in an offering that points at products | `monthly`, `annual`, `lifetime` |
| App user id | Who the purchase belongs to | device UUID, or your own account id after `logIn` |

A product grants one or more entitlements. A user is entitled while any active subscription (or a
lifetime purchase) grants it.

## 3. Data model (new migration 0012; `analytics_*` only)

```
analytics_apps            + bundle_id text, + package_name text     -- verified against every receipt
analytics_products        (id, app_id, store 'apple'|'google', product_id, kind 'subscription'|'lifetime',
                           period, unique(app_id, store, product_id))
analytics_entitlements    (id, app_id, key 'pro', name, unique(app_id, key))
analytics_product_entitlements (product_id, entitlement_id)
analytics_offerings       (id, app_id, key 'default', is_current bool)
analytics_packages        (id, offering_id, kind 'monthly'|'annual'|'weekly'|'lifetime'|'custom', position,
                           apple_product_id, google_product_id)
analytics_aliases         (app_id, account_id, user_id)             -- logIn links a device user to an account id (max 20 devices)
```

`analytics_subscriptions` already stores one row per original transaction with `user_id`, `status`,
`expires_at`, `auto_renew`, `environment`. It becomes the source of truth for entitlements. Nothing about
the existing analytics or revenue tables changes.

Entitlement for (app, user, environment) is computed by one SQL function:
- Take every subscription row of the user and their aliases, in the same environment.
- Keep rows with status `active` or `trial` and (`expires_at` is null or `expires_at` is in the future).
- Join through products to entitlement keys. Return `{ key, product_id, expires_at, will_renew, period_type, store }`.

Environment comes from the signed transaction (Apple) or Google's `testPurchase` flag, never from the client, and is stored on every subscription row so dashboard analytics keep debug and release apart. Entitlements deliberately ignore it (migration 0013): a sandbox purchase from TestFlight or App Review runs in a *release* build and must unlock the app; real users cannot make sandbox purchases.

## 4. Backend (one new edge function, `sdk`, with four routes)

All take `appKey` (public, already used for ingest). None of them trusts a claim from the client.

1. `POST /sdk/offerings` `{ appKey }`
   Returns the current offering as packages with store product ids and the entitlement keys each unlocks. Prices come from StoreKit or
   Play on the device, so they are always localised and correct.
2. `POST /sdk/validate`
   - iOS: `{ appKey, appUserId, environment, signedTransaction }`. The JWS is verified with the existing
     `apple-notifications/verify.ts` (certificate chain pinned to Apple Root G3). Then check
     `bundleId == analytics_apps.bundle_id`, and that the product is known.
   - Android: `{ appKey, appUserId, productId, purchaseToken }`. Verified with
     `purchases.subscriptionsv2.get` (existing `google.ts`), then check `packageName`.
   - On success: upsert the subscription row through the existing `analytics_apply_subscription` and
     bind it to `appUserId`. Return the entitlements (same shape as 3).
3. `POST /sdk/entitlements` `{ appKey, appUserId }`: returns current entitlements and `validUntil`.
4. `POST /sdk/login` `{ appKey, anonymousId, accountId }`: records the alias so purchases follow the account.

The existing `apple-notifications`, `play-notifications` and `revenuecat-webhook` functions keep
writing `analytics_subscriptions`, so renewals, cancellations, refunds and expiry reach entitlements
with no new code. The SDK re-fetches on foreground and when a push-free change is likely (after
purchase, restore, login).

Ownership rule when a transaction is already bound to a different user: the most recent caller who
presents a valid signed transaction wins (same as RevenueCat's default "transfer"). The old binding is
kept in history. Configurable per app later.

## 5. Security

- Validation is always server-side. A cached "pro = true" on the device is never the only evidence:
  the cache stores `validUntil`, and the SDK treats an expired cache as not entitled unless offline.
- iOS can also read `Transaction.currentEntitlements` locally (cryptographically verified by StoreKit)
  as an offline fallback, so a long flight does not lock out a paying user.
- Phase 2: the entitlement response is signed (ES256, public key fetched once and pinned) so a
  jailbroken device cannot trivially forge the cache.
- `appKey` stays public. The worst anyone can do with it is ask for entitlements of a user id they
  already know (random UUIDs), and rate limits apply per key and per IP.
- Android purchases must be acknowledged within 3 days or Google refunds them. The SDK acknowledges
  right after `sdk-validate` succeeds; the server acknowledges as a fallback.
- Multi-tenant note (public release): Apple needs no customer secret (signed JWS). Google needs the
  customer to invite one Smallharbor service-account email in their Play Console; our existing
  `google.ts` uses one service-account secret, which then serves all customers. No key uploads.

## 6. Swift SDK API (proposed)

Namespace is `Store`, so it does not collide with the existing tracking calls
(`Analytics.purchase(_ info:)`) or with RevenueCat's `Purchases` while an app migrates.

```swift
// once, after Analytics.configure(...)
let offerings = try await Store.offerings()          // current offering + packages (with StoreKit Product)
let pkg = offerings.current?.package(.annual)

let result = try await Store.purchase(pkg)            // StoreKit 2 flow, then server validation
switch result { case .success(let info): ...; case .cancelled: ...; case .pending: ... }

Store.isEntitled("pro")                               // sync, from cache; safe at launch
try await Store.refresh()                             // force server fetch
for await info in Store.entitlementUpdates { ... }    // AsyncStream, fires on any change
try await Store.restore()                             // AppStore.sync() + validate current entitlements
Store.logIn("user-123"); Store.logOut()
```

SwiftUI: `.task { for await _ in Store.entitlementUpdates {} }` is enough; a `@StateObject`-friendly
`StoreState` observable can wrap it.

Behaviour:
- Listens to `Transaction.updates` itself, validates each verified transaction, calls `finish()` only
  after the server accepted it.
- Emits the funnel events automatically (`paywall_shown`, `purchase_started`, `purchase_completed`,
  `purchase_cancelled`, `renewal`), so apps stop hand-writing them. Existing `StoreKitTracker`
  de-duplicates by transaction id, so using both is harmless.
- Cache: entitlements plus `cacheUntil` (soonest expiry, at most 7 days) in UserDefaults for now; moving it to the Keychain is a follow-up. Offline, trust the cache until `cacheUntil`; after that, StoreKit's own verified entitlements keep a paying
  user unlocked for at most a day.

Kotlin and JS mirror the same calls (`Store.offerings()`, `Store.purchase(pkg)`, `Store.isEntitled("pro")`, ...). JS also has `Store.subscriptions()` / `useSubscriptions()`, which return the offering already processed into plans (per-month price, savings, best value, owned state).

## 7. Dashboard

New "Products" section in the app sidebar:
- Products: add store product ids (with a hint if the id is spelled differently on the two stores).
- Entitlements: create keys (`pro`) and attach products.
- Offerings: pick packages, mark one as current. Changing the current offering needs no app update.
- Customers: per user, show their entitlements, source subscription, history, and a manual
  "grant entitlement" (promo) for support.
- App settings: bundle id and Android package name (required for validation).

## 8. Rollout, compatibility, risk

- Backend and dashboard first (no app review needed; nothing breaks, nothing calls them yet).
- SDK ships as a new minor version, opt-in. Existing apps keep tracking-only and are unaffected.
- First real use: a new Pagefold build behind a flag, validated in sandbox, before any public release.
- Risks to test hard: restore on a fresh install, user switching accounts, refund/revoke, billing
  retry and grace period, family sharing, offline launch, sandbox vs production mixing, clock changes.
- Testing is done with sandbox purchases on your devices. I cannot tap Subscribe for you.

## 9. Build order

1. DONE (not applied): migration 0012 plus the `sdk` function (offerings, entitlements, validate for iOS, login) with Deno tests.
2. DONE (unit-tested, not yet run with real purchases): Swift `Store` module. Needs a sandbox run on your iPhone.
3. Dashboard Products, Entitlements, Offerings, Customers screens.
4. Sandbox end-to-end on your iPhone (purchase, restore, renew, cancel, refund, expire).
5. Android `sdk-validate` plus Kotlin `Store`; then JS/Expo.
6. Signed entitlement responses, rate limits and quotas (shared with the public-launch work).

## 10. Decisions (defaults chosen 2026-12-28)

1. Namespace: `Store`.
2. Restore on another account: transfer to the newest caller.
3. Grace period after expiry: none in v1.
4. Bundle id and package name are mandatory and checked on every receipt.
5. The dashboard defines products (no auto-discovery).

## 11. Known limits of v1

- Account ids are the trust boundary for `logIn`: the app key is public, so anyone who guesses an account id
  (an email, a sequential number) can read that account's entitlements. They cannot create a purchase. Use
  unguessable ids; a developer-signed identity token is a planned hardening step (same exposure as RevenueCat).
- No rate limiting yet on the `sdk` function (shared with the public-launch work).
- Android: Google product ids in the catalog are `productId:basePlanId` for subscriptions (the same naming the Play notifications use) and the plain product id for lifetime. The SDK buys the base plan's regular offer (no promotional offers yet). Billing grace period / account hold are not honoured (no grace in v1).
- JS/Expo `Store` (in `sdk/`) is built on `expo-iap` and unit tested against a fake store; it has not been run on a device yet.
