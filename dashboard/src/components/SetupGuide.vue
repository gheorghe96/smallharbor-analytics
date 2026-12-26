<script setup lang="ts">
import { computed } from "vue";
import { initSnippet, navSnippet, eventsSnippet } from "../snippets";

const props = defineProps<{ appKey: string }>();
const init = computed(() => initSnippet(props.appKey));
const steps = computed(() => [
  { title: "Install", code: "npx expo install @react-native-async-storage/async-storage expo-application\nnpm install @smallharbor/analytics",
    note: "Bare React Native: install the same packages with npm, then run `cd ios && pod install`." },
  { title: "Initialise once, as early as possible", code: init.value,
    note: "The app key is public by design: it can only write events. `debug` defaults to __DEV__, so development builds are tagged Debug and release builds Release; switch between them in the dashboard." },
  { title: "Track navigation", code: navSnippet },
  { title: "Track screens and events", code: eventsSnippet },
]);
</script>

<template>
  <ol class="guide">
    <li v-for="(s, i) in steps" :key="i">
      <div class="head"><span class="num">{{ i + 1 }}</span><span class="title">{{ s.title }}</span></div>
      <pre class="code">{{ s.code }}</pre>
      <p v-if="s.note" class="note">{{ s.note }}</p>
    </li>
  </ol>
</template>

<style scoped>
.guide { list-style: none; margin: 0; padding: 0; }
.guide li { margin-bottom: 22px; min-width: 0; }
.head { display: flex; align-items: center; gap: 10px; margin-bottom: 8px; }
.num { width: 24px; height: 24px; border-radius: 50%; background: #409eff; color: #fff; font-size: 13px; font-weight: 600; display: inline-flex; align-items: center; justify-content: center; flex: none; }
.title { font-weight: 600; color: #1d2b3a; }
.code { max-width: 100%; box-sizing: border-box; overflow-x: auto; white-space: pre; margin: 0; }
.note { margin: 8px 0 0; font-size: 13px; line-height: 1.5; color: #606266; }
</style>
