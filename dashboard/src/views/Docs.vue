<script setup lang="ts">
import { ref, computed, onMounted, onBeforeUnmount } from "vue";
import { INGEST_URL } from "../supabase";

type P = "rn" | "ios" | "android";
type Code = Partial<Record<P, string>>;

const platform = ref<P>((localStorage.getItem("sh-platform") as P) || "rn");
const setPlatform = (p: P) => { platform.value = p; localStorage.setItem("sh-platform", p); };
const platforms: { id: P; label: string }[] = [
  { id: "rn", label: "React Native / Expo" },
  { id: "ios", label: "iOS (Swift)" },
  { id: "android", label: "Android (Kotlin)" },
];
const pick = (c: Code) => c[platform.value] ?? "";

const KEY = "shk_YOUR_APP_KEY";
const ENDPOINT = INGEST_URL;
const SDK = ENDPOINT.replace("/ingest", "/sdk");

// ------------------------------------------------------------------ code samples

const install: Code = {
  rn: `npx expo install @react-native-async-storage/async-storage expo-application
npm install @smallharbor/analytics

# Bare React Native: then run  cd ios && pod install`,
  ios: `// Xcode: File > Add Package Dependencies... > add the repository URL, product "SmallharborAnalytics".
// Or in Package.swift:
.package(url: "https://github.com/gheorghe96/smallharbor-analytics", from: "0.5.0")

// Requires iOS 14+ (purchases: iOS 15+). No third-party dependencies.`,
  android: `// 1. settings.gradle.kts: add JitPack under dependencyResolutionManagement > repositories
maven { url = uri("https://jitpack.io") }
// 2. app/build.gradle.kts:
dependencies {
    implementation("com.github.gheorghe96:smallharbor-analytics:0.5.0")
}
// minSdk 26. Purchases bring in Google Play Billing 8 automatically.`,
};

const init: Code = {
  rn: `import { init } from "@smallharbor/analytics";

// Once, as early as possible (root layout / index.js)
init({
  appKey: "${KEY}",
  endpoint: "${ENDPOINT}",
  // debug: true,   // optional, defaults to __DEV__
});`,
  ios: `import SmallharborAnalytics

@main struct MyApp: App {
    init() {
        Analytics.configure(
            appKey: "${KEY}",
            endpoint: "${ENDPOINT}"
            // debug: true,   // optional, defaults to the DEBUG build flag
        )
    }
    var body: some Scene { WindowGroup { ContentView() } }
}`,
  android: `import app.smallharbor.analytics.Analytics

class App : Application() {
    override fun onCreate() {
        super.onCreate()
        Analytics.configure(
            this,
            appKey = "${KEY}",
            endpoint = "${ENDPOINT}",
            autoTrackScreens = true,   // a screen_view per Activity; call Analytics.screen() for Compose
            // debug = true,           // optional, defaults to "is the app debuggable"
        )
    }
}`,
};

const events: Code = {
  rn: `import { track, screen, setUserProperties, TrackScreen } from "@smallharbor/analytics";

screen("onboarding_1");                                   // or <TrackScreen name="onboarding_1" />
track("button_tap", { id: "cta", step: 2, vip: true });   // string | number | boolean | null values
setUserProperties({ country: "MD", plan: "free" });

// Navigation: React Navigation
const tracker = createNavigationTracker(navigationRef);
<NavigationContainer ref={navigationRef} {...tracker}>...</NavigationContainer>
// Expo Router (root layout)
\u0069mport { useExpoRouterTracking } from "@smallharbor/analytics/expo-router";
useExpoRouterTracking();`,
  ios: `Analytics.screen("onboarding_1")                      // SwiftUI: OnboardingView().trackScreen("onboarding_1")
Analytics.track("button_tap", ["id": "cta", "step": 2, "vip": true])
Analytics.setUserProperties(["country": "MD", "plan": "free"])`,
  android: `Analytics.screen("onboarding_1")
Analytics.track("button_tap", mapOf("id" to "cta", "step" to 2, "vip" to true))
Analytics.setUserProperties(mapOf("country" to "MD", "plan" to "free"))`,
};

const identity: Code = {
  rn: `import { identify, reset, optOut, optIn, getUserId } from "@smallharbor/analytics";

identify(user.id, { plan: "pro" });   // after sign-in: links the anonymous user to your account id
await optOut();                        // consent screen: stops collecting and deletes queued events
await optIn();
await reset();                         // "delete my data": new anonymous id
getUserId();                           // the anonymous id (a UUID)

// Start disabled until the user consents:  init({ ..., startOptedOut: true })  then  optIn()`,
  ios: `Analytics.identify(account.id, ["plan": "pro"])   // after sign-in
Analytics.optOut()                                   // stops collecting, deletes queued events
Analytics.optIn()
Analytics.reset()                                    // new anonymous id
Analytics.userId                                     // the anonymous id (a UUID)

// Start disabled until the user consents:  Analytics.configure(..., startOptedOut: true)`,
  android: `Analytics.identify(account.id, mapOf("plan" to "pro"))   // after sign-in
Analytics.optOut()                                        // stops collecting, deletes queued events
Analytics.optIn()
Analytics.reset()                                         // new anonymous id
Analytics.userId                                          // the anonymous id (a UUID)

// Start disabled until the user consents:  Analytics.configure(..., startOptedOut = true)`,
};

const revenue: Code = {
  rn: `import { purchase, trialStarted, renewal, refund, cancelSubscription } from "@smallharbor/analytics";

// Only needed if you do NOT use Store (below); Store reports these for you.
trialStarted({ productId: "pro_yearly", currency: "EUR", transactionId: tx.id, period: "year" });
purchase({ productId: "pro_yearly", amount: 29.99, currency: "EUR", transactionId: tx.id, period: "year" });
renewal({ productId: "pro_yearly", amount: 29.99, currency: "EUR", transactionId: tx.id });
refund({ productId: "pro_yearly", amount: 29.99, currency: "EUR", transactionId: tx.id });`,
  ios: `// StoreKit 2 app with your own purchase code: one line reports purchases, trials, renewals and refunds
Analytics.trackStoreKitTransactions()

// Or report yourself (RevenueCat, StoreKit 1, ...):
Analytics.purchase(PurchaseInfo(productId: "pro_yearly", amount: 29.99, currency: "EUR", transactionId: txId, period: "year"))
Analytics.trialStarted(PurchaseInfo(productId: "pro_yearly", currency: "EUR", transactionId: txId))`,
  android: `// Only needed if you do NOT use Store (below); amount = priceAmountMicros / 1_000_000.0
Analytics.purchase(PurchaseInfo("pro_yearly", 29.99, "EUR", transactionId = orderId, period = "year"))
Analytics.trialStarted(PurchaseInfo("pro_yearly", 0.0, "EUR", transactionId = orderId))
Analytics.renewal(...)   Analytics.refund(...)   Analytics.cancelSubscription(...)`,
};

const storeStart: Code = {
  rn: `npx expo install expo-iap        // native store part; needs a development build (not Expo Go)
// app.json:  "plugins": ["expo-iap"]   then   npx expo prebuild

\u0069mport { init, Store } from "@smallharbor/analytics";
init({ appKey: "${KEY}", endpoint: "${ENDPOINT}" });
Store.start().catch(console.warn);   // validates purchases, keeps entitlements fresh`,
  ios: `import SmallharborAnalytics

Analytics.configure(appKey: "${KEY}", endpoint: "${ENDPOINT}")
Store.start()                        // validates purchases, keeps entitlements fresh`,
  android: `Analytics.configure(this, appKey = "${KEY}", endpoint = "${ENDPOINT}")
Store.start(this)                    // connects to Play Billing, validates purchases, keeps entitlements fresh`,
};

const storePaywall: Code = {
  rn: `import { Store, useEntitlement, useSubscriptions, StoreError } from "@smallharbor/analytics";

const isPro = useEntitlement("pro");                 // hook: instant, offline-safe, updates on renewals/expiry
const offering = await Store.offerings();            // current offering with live store prices, or null
offering?.packages.forEach((p) => console.log(p.title, p.displayPrice, p.kind));

try {
  const r = await Store.purchase(offering!.packages[0]);
  // r.status: "success" (entitlement really active) | "cancelled" | "pending" (Ask to Buy)
} catch (e) {
  if (e instanceof StoreError) console.log(e.code);  // not_active, rejected, network, billing_unavailable, ...
}

// Or let the SDK do the processing: one hook, paywall-ready plans.
const { plans, current, best, loading, error, busy, purchase, restore } = useSubscriptions();
// plans[i]: title, displayPrice, perMonthDisplay, savingsPercent, bestValue, owned, expiresAt, willRenew, isTrial, credits
// current: the plan the user owns (or null). purchase(plan) and restore() update everything by themselves.
// Without React: const { plans, current } = await Store.subscriptions();`,
  ios: `@State private var isPro = Store.isEntitled("pro")      // instant, offline-safe
@State private var offering: Store.Offering?

.task { offering = try? await Store.offerings().current }          // live StoreKit prices
.task { for await e in Store.entitlementUpdates { isPro = e.isActive("pro") } }

Button("\\(pkg.product.displayName) — \\(pkg.product.displayPrice)") {
    Task {
        switch try? await Store.purchase(pkg) {
        case .success:   break      // entitlement really active
        case .cancelled: break
        case .pending:   break      // Ask to Buy; arrives later through entitlementUpdates
        case nil:        break      // failed (Store.StoreError.notActive, .rejected, .network, ...)
        }
    }
}`,
  android: `val offering = Store.offerings().current                       // suspend; live Play prices
val pro by Store.entitlementUpdates.map { it.isActive("pro") }
    .collectAsState(Store.isEntitled("pro"))                  // instant, offline-safe

offering?.packages?.forEach { pkg ->
    Button(onClick = { scope.launch {
        try {
            when (Store.purchase(activity, pkg)) {
                is Outcome.Success -> {}     // entitlement really active
                Outcome.Cancelled  -> {}
                Outcome.Pending    -> {}     // slow payment; arrives later through entitlementUpdates
            }
        } catch (e: StoreException) { /* e.code: NOT_ACTIVE, REJECTED, NETWORK, BILLING_UNAVAILABLE ... */ }
    } }) { Text("\${pkg.productDetails.name} \${pkg.priceText}") }
}`,
};

const storeMore: Code = {
  rn: `await Store.restore();                 // new phone / reinstall: re-validates what the store says you own
await Store.refresh();                 // ask the backend for the current entitlements
await Store.logIn("acct_9f3a…");       // purchases follow YOUR account across devices (use an unguessable id)
await Store.logOut();                  // forget the account, start a fresh anonymous user
Store.isEntitled("pro");               // sync read from the cache
const stop = Store.subscribe((all) => console.log(all.pro?.expiresAt));  // call stop() to unsubscribe`,
  ios: `_ = try await Store.restore()              // new phone / reinstall
_ = try await Store.refresh()
try await Store.logIn("acct_9f3a…")          // purchases follow YOUR account across devices (use an unguessable id)
Store.logOut()                               // forget the account, start a fresh anonymous user
Store.isEntitled("pro")                      // sync read from the cache
let info = Store.entitlements["pro"]         // productId, expiresAt, willRenew, isTrial`,
  android: `Store.restore()                                 // new phone / reinstall
Store.refresh()
Store.logIn("acct_9f3a…")                       // purchases follow YOUR account across devices (use an unguessable id)
Store.logOut()                                  // forget the account, start a fresh anonymous user
Store.isEntitled("pro")                         // sync read from the cache
Store.entitlements["pro"]                       // productId, expiresAt, willRenew, isTrial`,
};

const serverApi = `# Your own backend can ask "is this user pro?" (public app key; trust comes from the store, not the client)
curl -X POST ${SDK}/entitlements \\
  -H 'content-type: application/json' \\
  -d '{"appKey":"${KEY}","appUserId":"<analytics user id>","environment":"release"}'
# -> { "entitlements": { "pro": { "active": true, "productId": "pro_yearly",
#       "expiresAt": "2027-01-01T00:00:00Z", "willRenew": true, "isTrial": false } }, "cacheUntil": "..." }`;

// ------------------------------------------------------------------ page structure

const sections = [
  { id: "overview", label: "Overview" },
  { id: "backend", label: "Set up your backend" },
  { id: "install", label: "1. Install" },
  { id: "init", label: "2. Initialise" },
  { id: "events", label: "3. Events & screens" },
  { id: "identity", label: "4. Users, consent" },
  { id: "revenue", label: "5. Revenue events" },
  { id: "purchases", label: "6. Purchases (Store)" },
  { id: "credits", label: "Credits (wallet)" },
  { id: "analysis", label: "Filters, alerts, sharing" },
  { id: "notifications", label: "7. Store notifications" },
  { id: "environments", label: "8. Debug vs Release" },
  { id: "dashboard", label: "9. Dashboard tour" },
  { id: "trouble", label: "10. Troubleshooting" },
];
const active = ref("overview");
let observer: IntersectionObserver | null = null;
onMounted(() => {
  observer = new IntersectionObserver((entries) => {
    const v = entries.filter((e) => e.isIntersecting).sort((a, b) => a.boundingClientRect.top - b.boundingClientRect.top)[0];
    if (v) active.value = v.target.id;
  }, { rootMargin: "-80px 0px -70% 0px" });
  sections.forEach((s) => { const el = document.getElementById(s.id); if (el) observer!.observe(el); });
});
onBeforeUnmount(() => observer?.disconnect());
function go(id: string) { document.getElementById(id)?.scrollIntoView({ behavior: "smooth", block: "start" }); active.value = id; }

const features = computed(() => [
  { t: "Product analytics", d: "Anonymous users, sessions, screens, custom events, funnels, retention, live event stream." },
  { t: "Revenue & subscriptions", d: "Purchases, trials, renewals, refunds, MRR and trial counts. Fed by the app and by Apple / Google server notifications." },
  { t: "Purchases (\"is this user pro?\")", d: "Offerings, purchase flow, receipt validation on the server and entitlements, so you do not need RevenueCat." },
]);

const dashTabs = [
  ["Overview", "Active users (DAU / WAU / MAU), new users, user activity and top events."],
  ["Events & screens", "Every event and screen with counts and trends; click one to see its properties."],
  ["Funnels", "Pick steps (events or screens) and see where users drop. Ordered or any-order, with a time window; split the funnel by platform, country, version and more. Templates included. CSV export."],
  ["Conversion", "The paywall page: funnel from install to purchase, time from install to paywall and to purchase, where users went after the paywall without buying, what follows any event, and conversion by platform, country, version or install week."],
  ["Retention", "Retention curve and cohorts by day or week. Count any event or one chosen event as coming back, on exactly day N or on any later day."],
  ["Users", "Search users (filter: paying only); open one to see their sessions, timeline and properties."],
  ["Live events", "Events as they arrive. Use it to verify an integration."],
  ["Revenue", "Net revenue (approximate USD), refunds, ARPU, revenue per payer by first-payment month (LTV), and revenue broken down by product, country, platform, period, currency or app version."],
  ["Subscriptions", "Trial, active, expired and refunded subscriptions, MRR with new and churned movement, renewal cohorts, and per-product refund rate and trial-to-paid."],
  ["Products & offerings", "Define entitlements, store products and the current offering. Changes apply to apps without an update."],
  ["Customers", "Look up a paying person by user id, your account id or a store transaction id: what they have access to right now and why, their subscriptions and purchases, linked accounts, and manual grants (give access for 7 days to forever without a purchase; never shortens real access, not counted as revenue). The app picks a grant up the next time it refreshes."],
  ["Store notifications", "Apple / Google server notifications received, and what they changed. Shows the URLs to configure."],
  ["Credits", "Turn the wallet on, server keys, credits granted and spent per day, spend by reason, top spenders, balances, and how many users ran out and bought more."],
  ["Alerts", "Rules that watch for silence, drops in users, revenue or paywall conversion, and refund spikes, plus a weekly summary. Feed here, optional webhook."],
  ["Data health & sharing", "Last event, silent hours, app versions seen, the app's time zone, read-only share links, and notes that appear on charts."],
  ["Setup", "Your app key, endpoint, bundle id, and integration snippets with the key filled in."],
];

const issues = [
  ["init says it could not link the project", "Run supabase login first and check the project ref (20 lowercase letters or digits). The CLI must be signed in to the account that owns the project."],
  ["Connect says the key was rejected or the URL is unreachable", "Use the project URL (https://REF.supabase.co) and the publishable / anon key from the project's Connect button, not the service-role or secret key. A paused free project must be resumed in Supabase first."],
  ["No events in the dashboard", "Check the Debug / Release switch (top right of the app page): debug builds only show under Debug. Open Live events while using the app. Verify the key and endpoint; set verbose: true / verbose = true to log SDK activity."],
  ["Store.offerings() returns null", "No offering is marked Current. In Products & offerings create an offering, add packages, and click Make current."],
  ["purchase throws not_active", "The store returned an old, expired transaction (common with sandbox accounts that already own the product). The user is not charged again; use Restore, or a fresh sandbox account."],
  ["purchase throws rejected (invalid_signature / wrong_bundle)", "The server only accepts transactions Apple/Google signed for this app. Check the iOS bundle id and Android package name under Products & offerings > Store ids, and test with a real sandbox / license-tester account (Xcode .storekit files work in Debug builds only)."],
  ["Prices missing for a package", "The store product id in the offering does not exist or is not approved in App Store Connect / Play Console. Android subscriptions use productId:basePlanId."],
  ["Entitlement stays off after a purchase on Android", "Test with a Google account that is a license tester and an app whose package name exists in Play Console. An install from the internal-testing link is the most reliable; a sideloaded build with that same package name also worked in our tests. Then grant the Smallharbor service account access to the app in Play Console."],
  ["No prices or packages when the app starts offline (Android)", "Google Play Billing needs a network, so the offerings cannot load; isEntitled still answers from the cache. The SDK reconnects by itself and Store.offerings() retries on demand. In React Native, reload the offerings from Store.onReady(() => …) so the paywall fills in when the connection returns."],
  ["pro turns off while offline", "A paid purchase made offline unlocks locally for up to 24 hours; after that it must reach the server once. Cached entitlements otherwise last until their expiry, at most 7 days."],
];
</script>

<template>
  <div class="docs">
    <aside class="toc">
      <div class="toc-title">Documentation</div>
      <a v-for="s in sections" :key="s.id" :class="{ on: active === s.id }" @click.prevent="go(s.id)" href="#">{{ s.label }}</a>
    </aside>

    <article class="content">
      <div class="top">
        <h1>Smallharbor SDK docs</h1>
        <el-radio-group :model-value="platform" size="small" @update:model-value="(v: any) => setPlatform(v)">
          <el-radio-button v-for="t in platforms" :key="t.id" :value="t.id">{{ t.label }}</el-radio-button>
        </el-radio-group>
      </div>
      <p class="lead">Analytics, revenue tracking and in-app purchases for React Native / Expo, iOS and Android apps. Pick your platform above; every example on this page follows it.</p>

      <section id="overview">
        <h2>Overview</h2>
        <div class="cards">
          <div v-for="f in features" :key="f.t" class="card"><b>{{ f.t }}</b><span>{{ f.d }}</span></div>
        </div>
        <p>How it works: your app sends events to the <code>ingest</code> endpoint with a public <b>app key</b> (it can only write). The key identifies your project; users are anonymous UUIDs generated on the device. Money and entitlements are never trusted from the app: purchases are verified with Apple's signed transactions and the Google Play API, and kept current by store server notifications.</p>
        <p class="note">Availability: the JS / Expo package <code>@smallharbor/analytics</code> (includes <code>Store</code>) is public on npm. The iOS and Android SDKs are installed from the source repository for now; public packages for both are planned.</p>
      </section>

      <section id="backend">
        <h2>Set up your backend (once)</h2>
        <p>Smallharbor runs in <b>your own Supabase project</b>. Your data stays in your account and nothing here is billed by us. The free Supabase plan is enough to try it; it pauses a project after a week without traffic and caps it at 500 MB, so use a paid plan for a live app.</p>
        <p><b>You need:</b> Node 18 or newer, a Supabase account, and the <a href="https://supabase.com/docs/guides/cli" target="_blank" rel="noopener">Supabase CLI</a> (the installer falls back to <code>npx supabase</code> if it is missing).</p>
        <ol>
          <li>Create a project at supabase.com. Your <b>project ref</b> is the 20 letters at the start of its URL (<code>abcdefghijklmnopqrst</code>.supabase.co), also under Project Settings → General → Reference ID.</li>
          <li>Sign in to the CLI: <code>supabase login</code>.</li>
          <li>Run the installer. It applies the 16 database migrations, deploys the five functions, creates your admin user (it asks for a password; an existing account keeps its password) and sets a token for Google Play notifications:</li>
        </ol>
        <pre class="code">npx @smallharbor/cli init --project-ref YOUR_PROJECT_REF --email you@example.com</pre>
        <p class="hint">It prints your project URL, the public anon key and, once, the Play notification token. Save the token; it is not shown again.</p>
        <ol start="4">
          <li>Open the dashboard: run <code>npx @smallharbor/cli dashboard</code> (it serves on your machine at <code>http://localhost:4173/dashboard/</code>) or use smallharbor.app/dashboard. Paste the project URL and anon key on the Connect screen and sign in with your email and password.</li>
          <li>Add an app, copy its app key, and set the SDK <code>endpoint</code> to <code>https://YOUR_PROJECT_REF.supabase.co/functions/v1/ingest</code>. The <b>Setup checklist</b> tab walks through the rest, including the Apple and Google notification URLs.</li>
        </ol>
        <p><b>Check it:</b> <code>npx @smallharbor/cli status --project-ref YOUR_PROJECT_REF</code> lists applied migrations and which functions answer. <b>Update:</b> <code>npx @smallharbor/cli update --project-ref YOUR_PROJECT_REF</code> applies new migrations and redeploys the functions; it is safe to repeat. <b>Google Play:</b> <code>npx @smallharbor/cli play --project-ref … --service-account key.json</code> stores your service-account key as a project secret, then invite its email in Play Console.</p>
        <p class="hint">Dashboard access is limited to the admin user the installer created. In Supabase → Authentication you can also turn off new sign-ups. The hosted dashboard at smallharbor.app only stores your project URL and public key in your browser; if you would rather not trust a website with your session, use the local dashboard command.</p>
      </section>

      <section id="install"><h2>1. Install</h2><pre class="code">{{ pick(install) }}</pre></section>

      <section id="init">
        <h2>2. Initialise</h2>
        <p>Create an app on the home page to get its key. Initialise once, as early as possible. Events tracked before initialisation finishes are buffered, not lost.</p>
        <pre class="code">{{ pick(init) }}</pre>
        <p class="hint">The key is public by design. The SDK keeps a local queue, batches events, retries with back-off when offline and survives restarts.</p>
      </section>

      <section id="events">
        <h2>3. Events &amp; screens</h2>
        <p><b>Screens</b> and <b>events</b> take a name and optional properties (strings, numbers, booleans). Sessions, <code>first_open</code>, <code>app_foreground</code> and <code>app_background</code> are tracked automatically. <b>User properties</b> describe the person (country, plan) and appear on the user page and as filters.</p>
        <pre class="code">{{ pick(events) }}</pre>
        <p class="hint">Name events like <code>paywall_viewed</code>, <code>onboarding_completed</code>, snake_case, past tense. Then build a funnel from them in the Funnels tab.</p>
      </section>

      <section id="identity">
        <h2>4. Users, identity &amp; consent</h2>
        <p>Every install gets an anonymous id. Call <b>identify</b> after sign-in to link it to your own account id. <b>optOut</b> stops all collection and deletes unsent events; <b>reset</b> forgets the user and starts a new one.</p>
        <pre class="code">{{ pick(identity) }}</pre>
      </section>

      <section id="revenue">
        <h2>5. Revenue events</h2>
        <p>If you use <b>Purchases (Store)</b> below, revenue is reported automatically and you can skip this step. If you handle purchases yourself (or with another library), report them so revenue, trials and subscriptions show up. The same transaction id is never counted twice, even if the app and Apple/Google both report it.</p>
        <pre class="code">{{ pick(revenue) }}</pre>
      </section>

      <section id="purchases">
        <h2>6. Purchases (Store): "is this user pro?"</h2>
        <p>The SDK shows your paywall products, runs the purchase, <b>validates it on the server</b> and gives you an entitlement such as <code>pro</code>. It works offline from a cache, follows the user across devices when you call <code>logIn</code>, and updates on renewals, cancellations and refunds.</p>

        <h3>a) Set up the stores</h3>
        <ul>
          <li><b>App Store Connect:</b> create the subscriptions (or a non-consumable for lifetime) and a Sandbox Apple Account.</li>
          <li><b>Google Play Console:</b> create the subscription with a base plan (or a one-time product for lifetime), upload a build to Internal testing, add license testers, and give the Smallharbor service account access to the app.</li>
        </ul>
        <h3>b) Define the catalog in this dashboard</h3>
        <p>Open your app → <b>Products &amp; offerings</b>: set the bundle id / package name, add an <b>entitlement</b> (<code>pro</code>), add your <b>store products</b> and attach them to it (Android subscriptions are <code>productId:basePlanId</code>), then create an <b>offering</b> (<code>default</code>) with packages (monthly, annual, lifetime) and mark it <b>Current</b>. You can change packages and the current offering later without shipping an app update.</p>
        <h3>c) Start the store</h3>
        <pre class="code">{{ pick(storeStart) }}</pre>
        <h3>d) Paywall and purchase</h3>
        <pre class="code">{{ pick(storePaywall) }}</pre>
        <h3>e) Restore, accounts, reading entitlements</h3>
        <pre class="code">{{ pick(storeMore) }}</pre>
        <h3>f) From your own backend</h3>
        <pre class="code">{{ serverApi }}</pre>

        <h3>Behaviour you can rely on</h3>
        <table class="tbl">
          <tr><td><b>Success means unlocked</b></td><td><code>purchase</code> reports success only when the package's entitlement is really active; otherwise it throws <code>not_active</code>.</td></tr>
          <tr><td><b>Finished after validation</b></td><td>The store transaction is finished/acknowledged only after the server accepted it, so a failed validation is retried on the next launch.</td></tr>
          <tr><td><b>Offline</b></td><td>Reads come from the cache. A paid purchase made while the server is unreachable unlocks locally for at most 24 hours.</td></tr>
          <tr><td><b>Restore / new device</b></td><td>The subscription moves to the newest caller; with <code>logIn</code> it follows your account.</td></tr>
          <tr><td><b>Sandbox / TestFlight</b></td><td>Test purchases unlock in release builds too; they are tagged Debug in analytics so they never pollute real revenue.</td></tr>
          <tr><td><b>Not supported yet</b></td><td>Consumables, Android promotional offers, billing grace period, per-user manual grants.</td></tr>
        </table>
      </section>

      <section id="credits">
        <h2>Credits (wallet), optional</h2>
        <p>For apps where each request costs credits (image or video generation, for example). Every user has a wallet. <b>Subscription credits</b> are added on every paid period and last while the subscription is active; <b>extra credits</b> come from one-time packs and never expire; <b>bonus credits</b> are gifts you add in the dashboard. Credits are spent in that order. Apps can use subscriptions only, subscriptions plus credits, or credits only.</p>
        <ol>
          <li>Dashboard → <b>Credits</b>: turn the wallet on and create a <b>server key</b> (secret, shown once).</li>
          <li><b>Products &amp; offerings</b>: set <i>credits per paid period</i> on subscriptions, and add credit packs (type <i>Credit pack</i>, created as a consumable in App Store Connect or a managed product in Google Play).</li>
          <li>Your backend checks and spends before doing the work. Spending must happen on your server: the app key is public, so an app alone cannot be trusted to charge itself.</li>
        </ol>
        <pre class="code">curl -s https://YOUR_PROJECT_REF.supabase.co/functions/v1/sdk/credits-spend \
  -H "Authorization: Bearer shs_..." \
  -d '{ "accountId": "user-42", "cost": 15, "requestId": "gen_9f2c", "reason": "video" }'
# 200 { "ok": true, "spent": 15, "balance": { "subscription": 65, "extra": 0, "bonus": 0, "total": 65 } }
# 402 { "error": "insufficient_credits", "shortBy": 7 }</pre>
        <table class="tbl">
          <tr><td><code>credits-check</code></td><td><code>{ accountId | userId, cost }</code> returns <code>{ ok, balance, shortBy }</code> without charging.</td></tr>
          <tr><td><code>credits-spend</code></td><td><code>{ accountId | userId, cost, requestId, reason? }</code>. The same <code>requestId</code> is charged once, so retries are safe. 402 when the balance is too low.</td></tr>
          <tr><td><code>credits-refund</code></td><td><code>{ accountId | userId, requestId }</code> gives a spend back to the credits it came from (once). Use it when the work failed.</td></tr>
          <tr><td><code>credits-balance</code></td><td><code>{ accountId | userId }</code> returns the balance by kind.</td></tr>
          <tr><td><code>credits-grant</code></td><td><code>{ accountId | userId, amount, note?, key? }</code> adds bonus credits; a repeated <code>key</code> is applied once.</td></tr>
        </table>
        <p class="hint"><code>accountId</code> is the id you pass to <code>logIn</code>; use <code>userId</code> (the app user id) for users without accounts. A wallet belongs to one user; after <code>logIn</code> an anonymous wallet joins the account's. Refunded purchases take back the credits they gave that were not spent yet. The balance also shows in the app: <code>POST /functions/v1/sdk/credits</code> with the app key and <code>appUserId</code> (read only).</p>
        <h3>In the app (React Native / Expo, 0.5.0)</h3>
        <pre class="code">const wallet = await Store.credits();          // null when the app has no credits; offline: last known balance
wallet?.total;  wallet?.subscription;  wallet?.extra;  wallet?.nextExpiry

Store.canAfford(15);                           // instant, from the last known balance: enable or disable the button
const live = useCredits();                     // React hook, follows purchases

// Buy a pack: package.credits tells you what it adds; it is consumed only after the server confirmed the grant.
const pack = offering.packages.find((p) => p.consumable);
const out = await Store.purchase(pack);       // out.grantedCredits, out.credits (creditsPending if the backend was unreachable)</pre>
        <p class="hint"><code>canAfford</code> is only for the interface. Charging happens on your backend with the server key, so a modified app cannot give itself credits.</p>
        <h3>In the app (Swift, 0.5.0)</h3>
        <pre class="code">let wallet = try await Store.credits()         // nil when the app has no credits; offline: last known balance
wallet?.total; wallet?.subscription; wallet?.extra; wallet?.nextExpiry

Store.canAfford(15)                            // instant, from the last known balance: enable or disable the button
for await c in Store.creditUpdates { ... }     // current wallet now, then on every change

// Buy a pack: it is consumed only after the backend confirmed the grant.
let pack = offerings.current!.packages.first { $0.isConsumable }!      // pack.credits = credits per purchase
switch try await Store.purchasePack(pack) {
case .success(let granted, let balance, let creditsPending): ...        // creditsPending: paid, backend unreachable
case .cancelled, .pending: ...
}</pre>
        <h3>In the app (Kotlin, 0.5.0)</h3>
        <pre class="code">val wallet = Store.credits()                   // null when the app has no credits; offline: last known balance
wallet?.total; wallet?.subscription; wallet?.extra; wallet?.nextExpiryMillis

Store.canAfford(15)                            // instant, from the last known balance: enable or disable the button
Store.creditUpdates.collect { wallet -> ... }  // current wallet now (null if none), then on every change

// Buy a pack: it is consumed only after the backend confirmed the grant.
val pack = offerings.current!!.packages.first { it.isConsumable }       // pack.credits = credits per purchase
when (val r = Store.purchasePack(activity, pack)) {
    is PackOutcome.Success -> r.granted; r.balance; r.creditsPending     // creditsPending: paid, backend unreachable
    PackOutcome.Cancelled, PackOutcome.Pending -> ...
}</pre>
        <p class="hint">Create a pack as a <i>consumable</i> product in App Store Connect and as a one-time product in Google Play.</p>
      </section>

      <section id="analysis">
        <h2>Filters, segments, alerts and sharing</h2>
        <h3>Filters and segments</h3>
        <p>The <b>Filter</b> button above Overview, Events, Funnels, Conversion, Retention, Revenue and Subscriptions narrows every report on the page: platform, country, app version, OS version, locale, paying or free, signed in or anonymous, new users, and any user property you set with <code>setUserProperty</code>. <b>Save as segment</b> keeps a combination under a name; pick it again from <b>Segments</b>. The filter is remembered per app.</p>
        <h3>Finding where users get stuck</h3>
        <p>Open <b>Conversion</b>. Set the paywall event (default <code>paywall_shown</code>) and which events count as bought. The page shows how many new users reached the paywall and bought, how long that took, and the very next thing non-buyers did. Split by app version or country: a group that converts far below the rest points at the cause.</p>
        <h3>Alerts</h3>
        <p>Add rules under <b>Alerts</b>. They are checked hourly; each waits out its cool-down before firing again. Start with <i>No events received</i>: it tells you when tracking breaks after a release. Add a webhook to get messages in Slack, Discord, Zapier, Make, or as a phone push through an <code>https://ntfy.sh/your-topic</code> address. Webhooks must be public https addresses. There is no email.</p>
        <h3>Sharing and notes</h3>
        <p><b>Data health &amp; sharing</b> creates a link that shows totals and charts only, without logging in and without any user or event detail. It is shown once when created, and can be revoked. Notes (a release, a price change, a campaign) draw as dashed lines on the Overview and Revenue charts; new app versions are marked automatically. Days follow the app's time zone, set on the same page (default UTC).</p>
        <h3>Export</h3>
        <p>Funnels, retention, events, subscriptions, products and revenue cohorts have an <b>Export CSV</b> button.</p>
        <p class="hint">Developers who installed with <code>npx @smallharbor/cli init</code> get these screens' database parts after upgrading to the CLI release that bundles migrations 0019–0021.</p>
      </section>

      <section id="notifications">
        <h2>7. Store notifications (recommended)</h2>
        <p>So renewals, cancellations and refunds are recorded even when the app is closed, configure the store to call us. The exact URLs are on the <b>Store notifications</b> tab of your app.</p>
        <ul>
          <li><b>Apple:</b> App Store Connect → your app → App Information → App Store Server Notifications, Version 2, for Production and Sandbox.</li>
          <li><b>Google:</b> Play Console → Monetize → Monetization setup → Real-time developer notifications (Pub/Sub topic with the Smallharbor push subscription).</li>
          <li><b>RevenueCat users:</b> a webhook is available as an alternative for existing setups.</li>
        </ul>
      </section>

      <section id="environments">
        <h2>8. Debug vs Release</h2>
        <p>Every user and event is tagged <b>debug</b> or <b>release</b>. By default, debug is on for development builds (<code>__DEV__</code> / <code>DEBUG</code> flag / debuggable APK), off for production. Use the Debug / Release switch in the app page to look at either one. Pass <code>debug</code> explicitly to override. Store purchases are tagged by Apple/Google themselves (sandbox vs production), never by the app.</p>
      </section>

      <section id="dashboard">
        <h2>9. Dashboard tour</h2>
        <table class="tbl"><tr v-for="t in dashTabs" :key="t[0]"><td><b>{{ t[0] }}</b></td><td>{{ t[1] }}</td></tr></table>
        <p class="hint">Revenue is converted to approximate USD with daily exchange rates. Delete an app from the home page; this removes its users, events and purchases.</p>
      </section>

      <section id="trouble">
        <h2>10. Troubleshooting</h2>
        <table class="tbl"><tr v-for="i in issues" :key="i[0]"><td><b>{{ i[0] }}</b></td><td>{{ i[1] }}</td></tr></table>
      </section>
    </article>
  </div>
</template>

<style scoped>
.docs { display: grid; grid-template-columns: 220px minmax(0, 1fr); gap: 32px; max-width: 1120px; margin: 0 auto; }
.toc { position: sticky; top: 80px; align-self: start; display: flex; flex-direction: column; gap: 2px; }
.toc-title { font-size: 11.5px; text-transform: uppercase; letter-spacing: .06em; color: var(--sh-muted); font-weight: 600; margin: 0 0 8px 10px; }
.toc a { padding: 6px 10px; border-radius: 8px; color: var(--sh-muted); font-size: 13.5px; text-decoration: none; cursor: pointer; }
.toc a:hover { background: var(--sh-hover); color: var(--sh-text); }
.toc a.on { background: var(--sh-accent-soft); color: var(--sh-accent); font-weight: 600; }
.content { min-width: 0; }
.top { display: flex; align-items: center; justify-content: space-between; gap: 12px; flex-wrap: wrap; position: sticky; top: 56px; z-index: 5; background: var(--sh-bg); padding: 10px 0; }
h1 { margin: 0; font-size: 24px; letter-spacing: -.02em; }
h2 { margin: 36px 0 10px; font-size: 19px; letter-spacing: -.01em; scroll-margin-top: 120px; }
h3 { margin: 22px 0 6px; font-size: 14.5px; }
.lead { color: var(--sh-muted); font-size: 15px; line-height: 1.6; margin: 4px 0 0; }
p, li { line-height: 1.65; font-size: 14px; }
.note { padding: 10px 14px; border-radius: 10px; background: var(--sh-accent-soft); font-size: 13px; }
.hint { margin: 8px 0 0; font-size: 12.5px; color: var(--sh-muted); }
.cards { display: grid; grid-template-columns: repeat(auto-fit, minmax(220px, 1fr)); gap: 12px; margin: 12px 0; }
.card { display: flex; flex-direction: column; gap: 6px; padding: 14px 16px; background: var(--sh-card); border: 1px solid var(--sh-border); border-radius: var(--sh-radius); font-size: 13.5px; line-height: 1.5; }
.card span { color: var(--sh-muted); }
pre.code { max-width: 100%; box-sizing: border-box; white-space: pre; margin: 8px 0; line-height: 1.55; }
.tbl { width: 100%; border-collapse: collapse; font-size: 13.5px; margin: 8px 0; }
.tbl td { padding: 10px 12px; border-top: 1px solid var(--sh-border); vertical-align: top; line-height: 1.55; }
.tbl td:first-child { width: 28%; }
@media (max-width: 860px) { .docs { grid-template-columns: 1fr; } .toc { display: none; } .top { top: 56px; } }
</style>
