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
.package(url: "git@github.com:gheorghe96/smallharbor-analytics.git", from: "0.1.0")`;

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
    implementation("app.smallharbor:analytics:0.1.0")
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
