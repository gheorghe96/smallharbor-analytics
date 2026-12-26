<script setup lang="ts">
import { computed, ref } from "vue";
import {
  initSnippet, navSnippet, eventsSnippet,
  swiftInstall, swiftInit, swiftEvents,
  androidInstall, androidInit, androidEvents,
  rnRevenue, swiftRevenue, androidRevenue, revenueCatSnippet,
} from "../snippets";

type Platform = "rn" | "ios" | "android";
type Step = { title: string; code: string; note?: string };

const props = defineProps<{ appKey: string }>();
const platform = ref<Platform>((localStorage.getItem("sh-platform") as Platform) || "rn");
const setPlatform = (p: Platform) => { platform.value = p; localStorage.setItem("sh-platform", p); };

const rn = computed<Step[]>(() => [
  { title: "Install", code: "npx expo install @react-native-async-storage/async-storage expo-application\nnpm install @smallharbor/analytics",
    note: "Bare React Native: install the same packages with npm, then run `cd ios && pod install`." },
  { title: "Initialise once, as early as possible", code: initSnippet(props.appKey),
    note: "The app key is public by design: it can only write events. `debug` defaults to __DEV__, so development builds are tagged Debug and release builds Release; switch between them in the dashboard." },
  { title: "Track navigation", code: navSnippet },
  { title: "Track screens and events", code: eventsSnippet },
  { title: "Track purchases and sign-in", code: rnRevenue },
  { title: "Optional: RevenueCat webhook", code: revenueCatSnippet(props.appKey) },
]);
const ios = computed<Step[]>(() => [
  { title: "Add the Swift package", code: swiftInstall, note: "iOS 14+, macOS 11+, tvOS 14+. No third-party dependencies." },
  { title: "Configure once at launch", code: swiftInit(props.appKey),
    note: "The app key is public by design: it can only write events. `debug` defaults to the DEBUG build flag, so Xcode runs are tagged Debug and archives Release." },
  { title: "Track screens and events", code: swiftEvents },
  { title: "Track purchases and sign-in", code: swiftRevenue },
  { title: "Optional: RevenueCat webhook", code: revenueCatSnippet(props.appKey) },
]);
const android = computed<Step[]>(() => [
  { title: "Add the library", code: androidInstall, note: "minSdk 26. No third-party dependencies." },
  { title: "Configure once in Application.onCreate", code: androidInit(props.appKey),
    note: "The app key is public by design: it can only write events. `debug` defaults to whether the app is debuggable, so debug builds are tagged Debug and release builds Release." },
  { title: "Track screens and events", code: androidEvents },
  { title: "Track purchases and sign-in", code: androidRevenue },
  { title: "Optional: RevenueCat webhook", code: revenueCatSnippet(props.appKey) },
]);
const steps = computed(() => ({ rn: rn.value, ios: ios.value, android: android.value })[platform.value]);
const tabs: { id: Platform; label: string }[] = [
  { id: "rn", label: "React Native / Expo" },
  { id: "ios", label: "iOS (Swift)" },
  { id: "android", label: "Android (Kotlin)" },
];
</script>

<template>
  <div>
    <el-radio-group :model-value="platform" size="small" class="plat" @update:model-value="(v: any) => setPlatform(v)">
      <el-radio-button v-for="t in tabs" :key="t.id" :value="t.id">{{ t.label }}</el-radio-button>
    </el-radio-group>
    <ol class="guide">
      <li v-for="(s, i) in steps" :key="platform + i">
        <div class="head"><span class="num">{{ i + 1 }}</span><span class="title">{{ s.title }}</span></div>
        <pre class="code">{{ s.code }}</pre>
        <p v-if="s.note" class="note">{{ s.note }}</p>
      </li>
    </ol>
  </div>
</template>

<style scoped>
.plat { margin-bottom: 18px; }
.guide { list-style: none; margin: 0; padding: 0; }
.guide li { margin-bottom: 22px; min-width: 0; }
.head { display: flex; align-items: center; gap: 10px; margin-bottom: 8px; }
.num { width: 24px; height: 24px; border-radius: 50%; background: #409eff; color: #fff; font-size: 13px; font-weight: 600; display: inline-flex; align-items: center; justify-content: center; flex: none; }
.title { font-weight: 600; color: #1d2b3a; }
.code { max-width: 100%; box-sizing: border-box; overflow-x: auto; white-space: pre; margin: 0; }
.note { margin: 8px 0 0; font-size: 13px; line-height: 1.5; color: #606266; }
</style>
