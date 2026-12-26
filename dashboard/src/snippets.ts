import { INGEST_URL } from "./supabase";

export const initSnippet = (appKey: string) => `import * as Analytics from "@smallharbor/analytics";

Analytics.init({
  appKey: "${appKey}",
  endpoint: "${INGEST_URL}",
  // debug: true,  // optional; defaults to __DEV__ (debug in dev builds, release otherwise)
});`;

export const navSnippet = `// React Navigation
import { createNavigationContainerRef, NavigationContainer } from "@react-navigation/native";
const ref = createNavigationContainerRef();
const tracker = Analytics.createNavigationTracker(ref);
<NavigationContainer ref={ref} {...tracker}>...</NavigationContainer>

// Expo Router (root layout)
import { useExpoRouterTracking } from "@smallharbor/analytics/expo-router";
useExpoRouterTracking();`;

export const eventsSnippet = `import { TrackScreen, track } from "@smallharbor/analytics";

<TrackScreen name="onboarding_1" />   // screen view
<TrackScreen name="paywall" />

track("purchase_completed", { plan: "annual" });   // custom event`;

// ---- Native iOS (Swift) ----

export const swiftInstall = `// Xcode: File > Add Package Dependencies... > paste the repository URL, add "SmallharborAnalytics".
// Or in Package.swift:
.package(url: "git@github.com:gheorghe96/smallharbor-analytics.git", from: "0.2.0")`;

export const swiftInit = (appKey: string) => `import SmallharborAnalytics

@main
struct MyApp: App {
    init() {
        Analytics.configure(
            appKey: "${appKey}",
            endpoint: "${INGEST_URL}"
            // debug: true,  // optional; defaults to the DEBUG build flag
        )
    }
    var body: some Scene { WindowGroup { ContentView() } }
}

// UIKit: call Analytics.configure(...) in application(_:didFinishLaunchingWithOptions:)`;

export const swiftEvents = `// SwiftUI: a screen view every time the view appears
OnboardingPage1().trackScreen("onboarding_1")

// UIKit / anywhere
Analytics.screen("paywall")
Analytics.track("purchase_completed", ["plan": "annual", "trial": true])
Analytics.setUserProperties(["country": "MD"])`;

// ---- Native Android (Kotlin) ----

export const androidInstall = `// 1. Publish the library to your local Maven (once, from the repo's android/ folder):
//      ./gradlew :analytics:publishToMavenLocal
// 2. settings.gradle.kts: add mavenLocal() under dependencyResolutionManagement > repositories
// 3. app/build.gradle.kts:
dependencies {
    implementation("app.smallharbor:analytics:0.2.0")
}`;

export const androidInit = (appKey: string) => `import app.smallharbor.analytics.Analytics

class App : Application() {
    override fun onCreate() {
        super.onCreate()
        Analytics.configure(
            this,
            appKey = "${appKey}",
            endpoint = "${INGEST_URL}",
            autoTrackScreens = true,  // a screen_view per Activity; use Analytics.screen() for Compose / fragments
            // debug = true,          // optional; defaults to whether the app is debuggable
        )
    }
}
// Register the class in AndroidManifest.xml: <application android:name=".App" ...>`;

export const androidEvents = `Analytics.screen("onboarding_1")
Analytics.track("purchase_completed", mapOf("plan" to "annual", "trial" to true))
Analytics.setUserProperties(mapOf("country" to "MD"))`;

// ---- Revenue / identify (all platforms) ----

export const rnRevenue = `// In your purchase code (e.g. after a StoreKit / Play Billing / RevenueCat purchase succeeds):
Analytics.trialStarted({ productId: "pro_yearly", currency: "EUR", transactionId: tx.id, period: "year" });
Analytics.purchase({ productId: "pro_yearly", amount: 29.99, currency: "EUR", transactionId: tx.id, period: "year" });
Analytics.renewal({ productId: "pro_yearly", amount: 29.99, currency: "EUR", transactionId: tx.id });
Analytics.refund({ productId: "pro_yearly", amount: 29.99, currency: "EUR", transactionId: tx.id });

// After sign-in, link the anonymous user to your own account id:
Analytics.identify(user.id, { plan: "pro" });`;

export const swiftRevenue = `// StoreKit 2 apps: one line, tracks purchases, trials, renewals and refunds automatically
Analytics.trackStoreKitTransactions()

// Or call it yourself (RevenueCat, StoreKit 1, ...):
Analytics.purchase(PurchaseInfo(productId: "pro_yearly", amount: 29.99, currency: "EUR", transactionId: txId, period: "year"))
Analytics.trialStarted(PurchaseInfo(productId: "pro_yearly", currency: "EUR", transactionId: txId))
Analytics.renewal(...)   Analytics.refund(...)   Analytics.cancelSubscription(...)

// After sign-in:
Analytics.identify(account.id, ["plan": "pro"])`;

export const androidRevenue = `// Call after a Play Billing / RevenueCat purchase succeeds. amount = priceAmountMicros / 1_000_000.0
Analytics.purchase(PurchaseInfo("pro_yearly", 29.99, "EUR", transactionId = orderId, period = "year"))
Analytics.trialStarted(PurchaseInfo("pro_yearly", 0.0, "EUR", transactionId = orderId))
Analytics.renewal(...)   Analytics.refund(...)   Analytics.cancelSubscription(...)

// After sign-in:
Analytics.identify(account.id, mapOf("plan" to "pro"))`;

export const revenueCatSnippet = (appKey: string) => `// Accurate server-side revenue (renewals, refunds, cancellations even when the app is closed):
// RevenueCat dashboard > Integrations > Webhooks > Add
//   URL:            ${INGEST_URL.replace("/ingest", "/revenuecat-webhook")}?appKey=${appKey}
//   Authorization:  Bearer <your REVENUECAT_WEBHOOK_SECRET>   (supabase secrets set REVENUECAT_WEBHOOK_SECRET=...)
//
// Then tell RevenueCat which analytics user a purchase belongs to (after Purchases.configure):
//   iOS:      Purchases.shared.attribution.setAttributes(["$smallharborUserId": Analytics.userId ?? ""])
//   Android:  Purchases.sharedInstance.setAttributes(mapOf("\\$smallharborUserId" to Analytics.userId))
//   JS:       Purchases.setAttributes({ $smallharborUserId: Analytics.getUserId() })
// Sandbox purchases appear under Debug, real ones under Release. Duplicates are ignored by transaction id.`;
