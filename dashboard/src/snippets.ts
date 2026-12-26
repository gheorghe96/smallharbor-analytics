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
