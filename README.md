# Smallharbor Analytics

First-party analytics for React Native / Expo apps and native iOS / Android apps. All clients speak the same ingest API, so one dashboard shows every app.

- `sdk/` — `@smallharbor/analytics` (npm). Anonymous user ID, sessions, screens, custom events, offline queue.
- `ios/` + root `Package.swift` — Swift package `SmallharborAnalytics` (iOS 14+, macOS 11+, tvOS 14+), no dependencies.
- `android/` — Kotlin library `app.smallharbor:analytics` (minSdk 26), no dependencies.
- `supabase/` — Postgres schema + RLS + `ingest` Edge Function.
- `dashboard/` — Vue 3 + Element Plus, served at https://smallharbor.app/dashboard.

## One-time setup

1. Create a Supabase project (free tier is fine to start; Pro $25/mo before real traffic).
2. Add your dashboard user (Authentication → Users → Add user, auto-confirm), then make it an admin:
   `insert into analytics_admins select id from auth.users where email = 'you@example.com';`
   Auth settings are left untouched, so the project can be shared with another app.
3. Link and deploy the backend:
   ```bash
   cd supabase && supabase link --project-ref <ref>
   supabase db push
   supabase functions deploy ingest --no-verify-jwt
   ```
4. Dashboard:
   ```bash
   cd dashboard && cp .env.example .env   # fill URL + anon key
   npm run dev                            # http://localhost:5173/dashboard/
   npm run deploy:site                    # builds into ../smallharbor-site/dashboard
   ```
   Then deploy `smallharbor-site` as usual (wrangler deploy).
5. SDK: `cd sdk && npm test`, then `npm login` and `npm publish --access public` (needs the `@smallharbor` npm org).

## Subscriptions (Purchases)
Offering/entitlement catalog in the dashboard, `Store` module for native iOS and Android: see [docs/quickstart-purchases.md](docs/quickstart-purchases.md) and the design in [docs/purchases-design.md](docs/purchases-design.md).

## Using it
Dashboard → New app → copy the generated snippet (contains the app key and endpoint) into the app.

## Native iOS (Swift)
Add the package (Xcode → Add Package Dependencies → `https://github.com/gheorghe96/smallharbor-analytics`, or `.package(url: "https://github.com/gheorghe96/smallharbor-analytics", from: "0.4.0")`), then:
```swift
import SmallharborAnalytics
Analytics.configure(appKey: "shk_...", endpoint: "https://<ref>.supabase.co/functions/v1/ingest")
Analytics.screen("paywall")                                  // or SwiftUI: PaywallView().trackScreen("paywall")
Analytics.track("purchase_completed", ["plan": "annual"])
Analytics.setUserProperties(["country": "MD"])
```
`debug` defaults to the `DEBUG` flag. Sessions, foreground/background and the final flush on backgrounding are automatic. Tests: `swift test` in the repo root.

## Native Android (Kotlin)
Add JitPack to the app's repositories (`maven { url = uri("https://jitpack.io") }` in `settings.gradle.kts`), then:
```kotlin
implementation("com.github.gheorghe96:smallharbor-analytics:0.4.0")
// Application.onCreate()
Analytics.configure(this, appKey = "shk_...", endpoint = "https://<ref>.supabase.co/functions/v1/ingest", autoTrackScreens = true)
Analytics.screen("paywall")
Analytics.track("purchase_completed", mapOf("plan" to "annual"))
```
`debug` defaults to whether the app is debuggable. Tests: `cd android && ./gradlew :analytics:testDebugUnitTest`.

Both native clients keep the same behaviour as the JS SDK: persistent anonymous ID, offline queue (1000 events) with 30 s backoff on 5xx/network errors, a rejected batch (4xx) is dropped, `optOut()` / `optIn()` / `reset()` / `flush()` / `userId`.

## Revenue, accounts and insights (0.2.0)
- **Purchases:** `purchase`, `renewal`, `trialStarted`, `refund`, `cancelSubscription` (JS: `Analytics.purchase({ productId, amount, currency, transactionId, period })`; Swift: `Analytics.purchase(PurchaseInfo(...))`; Kotlin: `Analytics.purchase(PurchaseInfo(...))`). Same `transactionId` is never counted twice. USD values use the approximate rates in the `analytics_fx` table.
- **StoreKit 2 (Swift):** `Analytics.trackStoreKitTransactions()` records purchases, trials, renewals and refunds automatically.
- **RevenueCat:** deploy `supabase/functions/revenuecat-webhook`, set `REVENUECAT_WEBHOOK_SECRET`, add the webhook in RevenueCat (`...?appKey=shk_...`, header `Authorization: Bearer <secret>`), and set the subscriber attribute `$smallharborUserId` to `Analytics.userId` so revenue attaches to the right user. Server-side events cover renewals, cancellations and refunds even when the app is closed.
- **Identify:** `Analytics.identify(accountId, props)` links the anonymous user to your own account id (searchable in the dashboard).
- **Dashboard:** Overview (DAU/WAU/MAU, stickiness, breakdowns), Revenue (net revenue, ARPU/ARPPU, trial→paid, by product/country/platform, recent purchases), Retention cohorts (D1–D30), Events explorer (trend + property breakdown), ordered Funnels with a time window, Users (search, filters, revenue), Live feed, per-user timeline with purchases and LTV.

## Notes
- The app key is public (ships in the app bundle); it can only write events. Reads require your login (RLS).
- Raw events can be pruned with `select analytics_prune_events(180)` (schedule via pg_cron).
- Privacy: the SDK sends a random device-generated UUID, no ads ID, no IP stored (country from the edge header only). Mention analytics in your privacy policy; `optOut()` / `reset()` are provided.

## Shared Supabase project: do not use `db push`
The backend runs in a Supabase project that also hosts another app, whose own migration history uses the same version numbers (0001–0013). A normal `supabase db push` here would treat these migrations as already applied and can break that app's pushes. Apply migrations with:

```
supabase link --project-ref <ref>
./supabase/apply-direct.sh
```

It runs every `supabase/migrations/*.sql` that has not been applied yet and tracks progress in `public.analytics_migrations`, without touching `supabase_migrations`. Only `analytics_*` objects may be created or changed.
