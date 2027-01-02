# @smallharbor/analytics

Lightweight first-party analytics for React Native and Expo. Anonymous user ID on first launch, sessions, screen views and custom events, with an offline queue. Data goes to your own Supabase backend and is viewed in your own dashboard.

## Install

```bash
npx expo install @react-native-async-storage/async-storage expo-application
npm install @smallharbor/analytics
```

Bare React Native: install the same packages with npm, then `cd ios && pod install`.

## Use

```ts
import * as Analytics from "@smallharbor/analytics";

Analytics.init({
  appKey: "shk_...",                                   // from your dashboard (New app)
  endpoint: "https://<project>.supabase.co/functions/v1/ingest",
  // debug: true,   // optional, defaults to __DEV__: dev builds are tagged "debug", release builds "release"
});
```

Screens and events:

```tsx
import { TrackScreen, useTrackScreen, track } from "@smallharbor/analytics";

<TrackScreen name="onboarding_1" />        // or useTrackScreen("paywall")
track("purchase_completed", { plan: "annual" });
Analytics.setUserProperties({ plan: "free" });
```

Navigation:

```tsx
// React Navigation
const ref = createNavigationContainerRef();
const tracker = Analytics.createNavigationTracker(ref);
<NavigationContainer ref={ref} {...tracker} />

// Expo Router (root layout)
import { useExpoRouterTracking } from "@smallharbor/analytics/expo-router";
useExpoRouterTracking();
```

## Subscriptions (Purchases)

`Store` gives you offerings, purchases and `isEntitled("pro")` without RevenueCat. It uses `expo-iap` for the native store part (optional peer dependency, development build required). See `docs/quickstart-purchases.md` section 4b.

```ts
import { Store, useEntitlement } from "@smallharbor/analytics";
await Store.start();
const offering = await Store.offerings();
const result = await Store.purchase(offering!.packages[0]);   // { status: "success" | "cancelled" | "pending" }
const isPro = useEntitlement("pro");                          // React hook
```

Paywall data, already processed (0.6.0): `useSubscriptions()` (or `await Store.subscriptions()` outside React) returns
`{ plans, current, best, active }` plus `loading`, `error`, `busy`, `reload`, `purchase(plan)` and `restore()`. Each plan has the
localised `displayPrice`, `perMonthDisplay`, `savingsPercent`, `bestValue`, and what the user owns (`owned`, `expiresAt`,
`willRenew`, `isTrial`). It follows purchases, renewals and reconnects by itself.

```tsx
const { plans, loading, busy, purchase } = useSubscriptions();
plans.map((p) => <Button key={p.id} title={`${p.title} ${p.displayPrice}${p.bestValue ? " ★" : ""}`} disabled={busy || p.owned} onPress={() => purchase(p)} />);
```

## Options

| Option | Default | Notes |
| --- | --- | --- |
| `appKey`, `endpoint` | required | Public app key and ingest URL |
| `debug` | `__DEV__` | `true` tags users and events as debug (separate Debug / Release views in the dashboard) |
| `verbose` | `false` | Log SDK activity to the console |
| `appVersion` | expo-application | Version string stored on the user |
| `flushIntervalSec` | `15` | Seconds between automatic sends |
| `batchSize` | `20` | Events that trigger an immediate send |
| `sessionTimeoutMs` | 30 min | Background time before a new session |
| `startOptedOut` | `false` | Start disabled until `optIn()` (consent) |

Other functions: `flush()`, `getUserId()`, `optOut()`, `optIn()`, `reset()`.

## Privacy

The SDK sends a random device-generated UUID, platform, OS and app version, device model, locale and your events. No advertising ID. Country comes from the request header only. Mention analytics in your privacy policy.

Needs the backend from the Smallharbor Analytics repo (Supabase schema + `ingest` function).

MIT

## Credits (optional wallet)

For apps where each request costs credits. Turn it on in the dashboard (Credits tab), give products their credits, then:

```ts
import { Store, useCredits } from "@smallharbor/analytics";

const wallet = await Store.credits();   // null when the app has no credits; offline: last known balance
Store.canAfford(15);                    // instant, for enabling a button; advisory only
const live = useCredits();              // hook: follows purchases and refreshes

const pack = (await Store.offerings())!.packages.find((p) => p.consumable)!;   // pack.credits = credits per purchase
const out = await Store.purchase(pack); // out.grantedCredits, out.credits; creditsPending when offline
```

Spending is done by your backend with a server key (`credits-check`, `credits-spend`, `credits-refund`); see the dashboard Docs.
