# Quickstart: subscriptions with Smallharbor Purchases

You will: set up the catalog in the dashboard, add the SDK, show a paywall, buy in the sandbox, and see the result.
Everything here is "is this user pro?" without RevenueCat. Time: about 30 minutes plus store setup.

## 1. Store setup (once per app)

**App Store Connect**
1. App → Monetization → Subscriptions: create a group and your products (e.g. `pro_monthly`, `pro_yearly`). For a lifetime unlock create a *Non-Consumable* in-app purchase (`pro_lifetime`).
2. Users and Access → Sandbox → create a *Sandbox Apple Account* (a fresh email you control).
3. (Recommended) App Information → App Store Server Notifications: set the URL shown in dashboard → your app → *Store notifications* for Production and Sandbox, Version 2. This keeps renewals, cancellations and refunds current when the app is closed.

**Google Play Console**
1. App → Monetize → Subscriptions: create the subscription and a *base plan* (e.g. product `pro`, base plan `monthly`). For lifetime create a *one-time product* (`pro_lifetime`).
2. Upload a build to an *Internal testing* track and add yourself as a tester. Setup → License testing: add your Google account.
3. Users and permissions: the Smallharbor service account needs *View financial data* and *Manage orders and subscriptions* on this app. (Real-time Play notifications (Pub/Sub) are optional and not yet explained in the dashboard; without them renewals and refunds are picked up when the app next validates.)

## 2. Dashboard (https://smallharbor.app/dashboard)

1. **New app** → copy the app key and the endpoint.
2. **Products & offerings**
   - *Store ids*: iOS bundle id (required) and Android package name (defaults to the bundle id).
   - *Entitlements*: add `pro`.
   - *Products*: add each store product id and choose what it unlocks.
     App Store: `pro_monthly`. Google Play subscription: `productId:basePlanId`, e.g. `pro:monthly`. Google one-time: just `pro_lifetime`.
   - *Offerings*: create `default`, add packages (Monthly, Annual, Lifetime) pointing at the products, mark it **Current**.
3. The checklist at the top turns green when it is ready. You can change the offering later without an app update.

## 3. iOS (Swift, iOS 15+)

Add the package (Xcode → Add Package Dependencies; for a local checkout choose *Add Local…* and pick the repo root), then:

```swift
import SwiftUI
import StoreKit              // for pkg.product.displayName / displayPrice
import SmallharborAnalytics

@main struct MyApp: App {
    init() {
        Analytics.configure(appKey: "shk_…", endpoint: "https://<project>.supabase.co/functions/v1/ingest")
        Store.start()               // validates purchases, keeps entitlements fresh
    }
    var body: some Scene { WindowGroup { RootView() } }
}

struct RootView: View {
    @State private var isPro = Store.isEntitled("pro")      // instant, works offline
    @State private var offering: Store.Offering?
    @State private var message = ""

    var body: some View {
        VStack(spacing: 12) {
            Text(isPro ? "You are Pro" : "Free").font(.title)
            ForEach(offering?.packages ?? []) { pkg in
                Button("\(pkg.product.displayName) — \(pkg.product.displayPrice)") {
                    Task {
                        switch try? await Store.purchase(pkg) {
                        case .success: message = "Thank you!"
                        case .cancelled: message = "Cancelled"
                        case .pending: message = "Waiting for approval"
                        case nil: message = "Purchase failed"
                        }
                    }
                }
            }
            Button("Restore purchases") { Task { _ = try? await Store.restore() } }
            Text(message).font(.footnote)
        }
        .task { offering = try? await Store.offerings().current }
        .task { for await e in Store.entitlementUpdates { isPro = e.isActive("pro") } }
    }
}
```

Test: run on a device (or simulator) and sign in under Settings → Developer → *Sandbox Apple Account*. Use a **real** sandbox account: the server only accepts Apple-signed Sandbox/Production transactions. Xcode's local `.storekit` file works for UI work in **Debug builds only**: the purchase unlocks locally and the console prints a warning that it was not validated by the server.

## 4. Android (Kotlin, minSdk 26)

In the app: add JitPack to `dependencyResolutionManagement > repositories` in `settings.gradle.kts`:

```kotlin
maven { url = uri("https://jitpack.io") }
```

then

```kotlin
implementation("com.github.gheorghe96:smallharbor-analytics:0.5.0")

// Application.onCreate()
Analytics.configure(this, appKey = "shk_…", endpoint = "https://<project>.supabase.co/functions/v1/ingest")
Store.start(this)

// In a ViewModel / composable
val offering = Store.offerings().current                    // suspend
val pro by Store.entitlementUpdates.map { it.isActive("pro") }.collectAsState(Store.isEntitled("pro"))
offering?.packages?.forEach { pkg ->
    Button(onClick = { scope.launch { Store.purchase(activity, pkg) } }) { Text("${pkg.productDetails.name} ${pkg.priceText}") }
}
```
`Store.purchase` returns `Outcome.Success`, `Cancelled` or `Pending`. Restore: `Store.restore()`.

Test: install the app **from the Play internal testing link** (the most reliable; a sideloaded build with the same package name also worked in our tests), signed in with a license-tester account. Test purchases are free and renew every few minutes.

## 4b. React Native / Expo

Purchases use [`expo-iap`](https://github.com/hyodotdev/openiap) for the native store part (StoreKit 2 / Play Billing); `@smallharbor/analytics` does the validation, entitlements and cache. It needs a **development build** (not Expo Go) because it has native code.

```bash
npx expo install expo-iap @smallharbor/analytics @react-native-async-storage/async-storage
```

Add the `expo-iap` config plugin in `app.json` (`"plugins": ["expo-iap"]`), then `npx expo prebuild` / EAS build. On iOS enable the In-App Purchase capability.

```tsx
import { useState } from "react";
import { Button, Text, View } from "react-native";
import { init, Store, useEntitlement, useSubscriptions, StoreError } from "@smallharbor/analytics";

init({ appKey: "shk_…", endpoint: "https://<project>.supabase.co/functions/v1/ingest" });
Store.start().catch(console.warn);          // validates purchases, keeps entitlements fresh

export default function Paywall() {
  const isPro = useEntitlement("pro");      // instant, works offline, updates on renewals/expiry
  // Plans come back already processed: live price, price per month, savings, best value, what the user owns.
  const { plans, current, loading, error, busy, purchase, restore } = useSubscriptions();
  const [msg, setMsg] = useState("");

  async function buy(plan: (typeof plans)[number]) {
    try {
      const r = await purchase(plan);
      setMsg(r.status === "success" ? "Thank you!" : r.status === "pending" ? "Waiting for approval" : "Cancelled");
    } catch (e) { setMsg(e instanceof StoreError ? e.code : String(e)); }
  }

  if (loading) return <Text>Loading…</Text>;
  return (
    <View>
      <Text>{isPro ? `You are Pro (${current?.title})` : "Free"}</Text>
      {error && <Text>Could not load prices: {error.message}</Text>}
      {plans.map((p) => (
        <Button key={p.id} disabled={busy || p.owned}
          title={`${p.title} — ${p.displayPrice}${p.perMonthDisplay ? ` (${p.perMonthDisplay}/mo)` : ""}${p.bestValue ? ` · save ${p.savingsPercent}%` : ""}`}
          onPress={() => buy(p)} />
      ))}
      <Button title="Restore purchases" disabled={busy} onPress={() => restore()} />
      <Text>{msg}</Text>
    </View>
  );
}
```

`useSubscriptions()` (0.6.0) loads the current offering, follows purchases, renewals, expiry and reconnects, and returns `plans`, `current`, `best`, `active`, `loading`, `error`, `busy`, `reload`, `purchase(plan)` and `restore()`. Each plan has `displayPrice`, `perMonthDisplay`, `savingsPercent`, `bestValue`, `owned`, `expiresAt`, `willRenew`, `isTrial`, `credits` and `consumable`. Outside React use `await Store.subscriptions()`. The lower-level `Store.offerings()` and `Store.purchase(pkg)` still work if you want the raw packages.

Same behaviour as native: `purchase` resolves `success` only when the package's entitlement is really active (otherwise it throws `StoreError` with code `not_active`), the store transaction is finished only after the server accepted it, and a paid purchase made while offline unlocks locally for at most 24 hours. `Store.logIn(accountId)` / `Store.logOut()` work as on native. Without `expo-iap` installed `Store.start()` rejects with code `no_iap_library` (analytics keep working).

**Offline at launch.** If the store can't be reached (Play Billing needs a network), `Store.start()` rejects with `billing_unavailable`, `isEntitled` keeps answering from the cache, and the SDK reconnects by itself (3 s, 6 s, 12 s … up to 8 tries, and again whenever the app returns to the foreground). `Store.offerings()` also reconnects on demand. `Store.onReady(cb)` fires each time the connection comes back, so a paywall that opened offline can reload its offerings. On Android the native `Store` does the same sync retry at launch and on foreground; iOS needs nothing because StoreKit works offline.

## 5. Check it worked

- Dashboard → *Subscriptions*: the subscription appears (Debug toggle for sandbox/test purchases).
- Dashboard → *Live events*: `paywall_…`, `purchase_started`, `purchase_completed`.
- `Store.isEntitled("pro")` is `true` immediately after the purchase, after a restart, and in airplane mode (until the cached answer expires, at most 7 days or the subscription end).

## Behaviour to know

- **Server-validated.** Apple's signature (or Google's API) is checked on the server; the app never trusts its own flag alone.
- **Sandbox purchases unlock release builds** (TestFlight, App Review, Play license testers); real users can only make real purchases. Dashboard analytics keep sandbox/test (Debug) and real (Release) apart.
- **Accounts.** Without `Store.logIn("your-user-id")` the user is an anonymous device user, and Restore on a new device re-attaches the purchase. With `logIn`, purchases follow the account across devices. Use unguessable ids (the app key is public).
- **Offline.** A paid purchase made while the server is unreachable unlocks locally for up to a day and is validated on the next launch.
- **Not yet:** promotional / introductory offers on Android, billing grace period, consumables, React Native / Expo (`Store` is native only for now).

## Troubleshooting

| Symptom | Cause |
|---|---|
| `rejected("wrong_bundle")` | Bundle id in dashboard ≠ app's bundle id |
| `rejected("invalid_signature")` | A local Xcode StoreKit transaction in a Release build (Debug builds unlock locally instead); use a Sandbox Apple Account |
| `rejected("invalid_purchase")` (Android) | Google rejected the token: wrong package name, or the service account has no access to this app |
| `rejected("play_not_configured")` | The backend has no Play service account secret |
| Offering has no packages | Product ids don't exist in the store (or not approved/active), or a Google id is missing `:basePlanId` |
| `isEntitled` stays false after a purchase | Product isn't attached to an entitlement in *Products & offerings* |

## Credits (optional)

Apps that charge credits per request (image or video generation) turn on **Credits** in the dashboard, give subscriptions credits per period and add *Credit pack* products. In React Native / Expo: `await Store.credits()`, `Store.canAfford(cost)` (UI only), `useCredits()`, and `Store.purchase(pack)` for packs (`out.grantedCredits`). The charge itself is made by your backend with a server key. Swift: `try await Store.credits()`, `Store.canAfford(cost)`, `Store.creditUpdates`, `Store.purchasePack(pack)`. Kotlin: `Store.credits()`, `Store.canAfford(cost)`, `Store.creditUpdates`, `Store.purchasePack(activity, pack)`. The native helpers ship with the next release tag.
