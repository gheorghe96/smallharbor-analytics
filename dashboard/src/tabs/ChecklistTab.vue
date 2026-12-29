<script setup lang="ts">
import { ref, computed, onMounted } from "vue";
import { ElMessage } from "element-plus";
import { supabase } from "../supabase";
import { rpc, rel } from "../api";

const props = defineProps<{ id: string; days: number }>();
const emit = defineEmits<{ (e: "goto", tab: string): void }>();

const s = ref<any>(null);
const appKey = ref("");
const loading = ref(false);

async function load() {
  loading.value = true;
  s.value = (await rpc("analytics_setup_status", { p_app: props.id }))[0] ?? null;
  appKey.value = (await supabase.from("analytics_apps").select("app_key").eq("id", props.id).single()).data?.app_key ?? "";
  loading.value = false;
}
onMounted(load);

type State = "ok" | "todo" | "warn" | "na" | "later";
type Item = { key: string; title: string; state: State; detail: string; help?: string; tab?: string; action?: string };
type Group = { title: string; blurb: string; items: Item[] };

const base = import.meta.env.VITE_SUPABASE_URL;
const appleUrl = computed(() => `${base}/functions/v1/apple-notifications?appKey=${appKey.value}`);
const playUrl = computed(() => `${base}/functions/v1/play-notifications?appKey=${appKey.value}&token=YOUR_PLAY_PUSH_TOKEN`);

const n = (v: unknown) => Number(v ?? 0);
const groups = computed<Group[]>(() => {
  const d = s.value;
  if (!d) return [];
  const apple = n(d.apple_products), google = n(d.google_products), products = apple + google;
  const hasId = (apple > 0 && !!d.bundle_id) || (google > 0 && !!(d.package_name || d.bundle_id)) || (products === 0 && !!(d.bundle_id || d.package_name));
  const idDetail = !products
    ? (d.bundle_id || d.package_name ? "Saved." : "Set the iOS bundle id and/or the Android package name; purchases are only accepted for this app.")
    : apple > 0 && !d.bundle_id ? "Apple products need the iOS bundle id."
    : google > 0 && !(d.package_name || d.bundle_id) ? "Google products need the Android package name (or the shared bundle id)."
    : "Saved.";

  const note = (src: "apple" | "play"): Item => {
    const count = n(src === "apple" ? d.apple_notes : d.play_notes);
    const last = src === "apple" ? d.apple_last : d.play_last;
    const failed = n(src === "apple" ? d.apple_failed_24h : d.play_failed_24h);
    const used = (src === "apple" ? apple : google) > 0;
    const name = src === "apple" ? "App Store Server Notifications" : "Google Play real-time notifications";
    if (!used) return { key: src, title: name, state: "na", detail: `Not needed: no ${src === "apple" ? "Apple" : "Google"} products yet.` };
    if (failed > 0) return { key: src, title: name, state: "warn", detail: `${failed} failed in the last 24 h. Open Store notifications to see why.`, tab: "notifications", action: "View log" };
    if (count > 0) return { key: src, title: name, state: "ok", detail: `${count} received, last ${rel(last)}.` };
    return {
      key: src, title: name, state: "todo", tab: "notifications", action: "Show URL",
      detail: src === "apple"
        ? "None received yet. Without them, renewals, cancellations and refunds are only seen when the user opens the app."
        : "None received yet. Without them, renewals, cancellations and refunds are only seen when the user opens the app.",
      help: src === "apple"
        ? "App Store Connect → your app → App Information → App Store Server Notifications: set the URL below for Production and Sandbox, Version 2, then send a test notification."
        : "Play Console → Monetization setup → Real-time developer notifications: use a Pub/Sub topic whose push subscription targets the URL below (with your push token), then send a test notification.",
    };
  };

  const started = n(d.started_events), done = n(d.purchase_events);
  return [
    { title: "1. Connect the app", blurb: "The SDK is installed and sending events.", items: [
      d.events_total > 0
        ? { key: "sdk", title: "SDK is sending events", state: "ok", detail: `${Number(d.events_total).toLocaleString()} events, last ${rel(d.last_event_at)} (${d.last_event_env}).` }
        : { key: "sdk", title: "SDK is sending events", state: "todo", detail: "No events yet. Install the SDK and call configure with this app's key, then open the app once.", tab: "setup", action: "Open setup" },
    ] },
    { title: "2. Describe your products", blurb: "Create the products in App Store Connect / Play Console first, then map them here.", items: [
      { key: "ids", title: "App identifiers", state: hasId ? "ok" : "todo", detail: idDetail, tab: "products", action: hasId ? undefined : "Set identifiers" },
      n(d.entitlements) > 0
        ? { key: "ent", title: "An entitlement exists", state: "ok", detail: `${d.entitlements} defined. Your code checks it, e.g. isEntitled("pro").` }
        : { key: "ent", title: "An entitlement exists", state: "todo", detail: "Add one such as “pro”. It is the name your app asks about, not a product.", tab: "products", action: "Add entitlement" },
      products > 0
        ? { key: "prod", title: "Products added", state: "ok", detail: `${apple} Apple, ${google} Google. Ids must match the store exactly (Google subscriptions: productId:basePlanId).` }
        : { key: "prod", title: "Products added", state: "todo", detail: "Add the store product ids you created in the store consoles.", tab: "products", action: "Add products" },
      products > 0 && n(d.unmapped_products) > 0
        ? { key: "map", title: "Every product unlocks an entitlement", state: "warn", detail: `${d.unmapped_products} product(s) unlock nothing, so buying them would not turn anything on.`, tab: "products", action: "Fix" }
        : { key: "map", title: "Every product unlocks an entitlement", state: products > 0 ? "ok" : "todo", detail: products > 0 ? "All products are mapped." : "Add products first.", tab: products > 0 ? undefined : "products" },
      d.current_offering && n(d.current_packages) > 0
        ? { key: "off", title: "A current offering with packages", state: "ok", detail: `“${d.current_offering}” with ${d.current_packages} package(s). This is what the app fetches and shows.` }
        : { key: "off", title: "A current offering with packages", state: "todo", detail: d.current_offering ? "The current offering has no packages." : "Create an offering, add packages and mark it current.", tab: "products", action: "Build offering" },
    ] },
    { title: "3. Store notifications", blurb: "Let Apple and Google tell us about renewals, cancellations and refunds even when the app is closed.", items: [note("apple"), note("play")] },
    { title: "4. Test a purchase", blurb: "Buy once with a sandbox / license-tester account and watch it arrive.", items: [
      started > 0
        ? { key: "started", title: "A purchase was started", state: "ok", detail: `${started} purchase attempt(s) tracked, so the app is loading the offering and showing it.` }
        : { key: "started", title: "A purchase was started", state: "todo", detail: "Open the app, show your paywall and tap a package. Use a sandbox Apple account or a Google license tester." },
      done > 0
        ? { key: "done", title: "A purchase was validated", state: "ok", detail: `${done} completed, last ${rel(d.last_purchase_event_at)}. The store receipt was verified and the entitlement turned on.` }
        : started > 0
          ? { key: "done", title: "A purchase was validated", state: "warn", detail: "Purchases were started but none completed. Check Live events for purchase_failed and its reason.", tab: "live", action: "Live events" }
          : { key: "done", title: "A purchase was validated", state: "todo", detail: "Complete the purchase; the server verifies it with Apple or Google." },
      n(d.subscriptions) > 0
        ? { key: "sub", title: "It shows under Subscriptions", state: "ok", detail: `${d.subscriptions} subscription / purchase row(s) recorded.`, tab: "subscriptions", action: "Open" }
        : { key: "sub", title: "It shows under Subscriptions", state: "todo", detail: "Nothing recorded yet." },
    ] },
    { title: "5. Go live", blurb: "Real money, after the store approves the app.", items: [
      n(d.release_subscriptions) > 0
        ? { key: "live", title: "A real (Release) purchase arrived", state: "ok", detail: `${d.release_subscriptions} Release subscription row(s). Switch the toolbar to Release to see revenue.` }
        : { key: "live", title: "A real (Release) purchase arrived", state: "later", detail: "Nothing yet. This appears after the app is live in the store and someone pays." },
    ] },
  ];
});

const counted = computed(() => groups.value.flatMap((g) => g.items).filter((i) => i.state !== "na" && i.state !== "later"));
const doneCount = computed(() => counted.value.filter((i) => i.state === "ok").length);
const percent = computed(() => (counted.value.length ? Math.round((doneCount.value / counted.value.length) * 100) : 0));
const nextStep = computed(() => counted.value.find((i) => i.state !== "ok"));

const open = ref<string | null>(null);
async function copy(t: string) { await navigator.clipboard.writeText(t); ElMessage.success("Copied"); }
const icon: Record<State, string> = { ok: "✓", todo: "", warn: "!", na: "–", later: "…" };
</script>

<template>
  <div v-if="s" v-loading="loading">
    <el-card class="top">
      <div class="head">
        <el-progress type="circle" :percentage="percent" :width="84" :status="percent === 100 ? 'success' : undefined" />
        <div class="grow">
          <h3>{{ percent === 100 ? "Everything is set up" : "Finish setting up purchases" }}</h3>
          <p v-if="nextStep" class="muted">Next: <b>{{ nextStep.title }}</b>. {{ nextStep.detail }}</p>
          <p v-else class="muted">The app can fetch products, sell them and track every change. Real revenue appears under Release once the store approves the app.</p>
        </div>
        <el-button @click="load">Re-check</el-button>
      </div>
    </el-card>

    <el-card v-for="g in groups" :key="g.title" class="grp">
      <template #header><b>{{ g.title }}</b><span class="blurb"> {{ g.blurb }}</span></template>
      <div v-for="i in g.items" :key="i.key" class="row" :class="i.state">
        <span class="dot">{{ icon[i.state] }}</span>
        <div class="grow">
          <div class="t">{{ i.title }}</div>
          <div class="d">{{ i.detail }}</div>
          <div v-if="i.help && open === i.key" class="help">
            {{ i.help }}
            <div class="url">
              <el-input :model-value="i.key === 'apple' ? appleUrl : playUrl" readonly size="small" />
              <el-button size="small" @click="copy(i.key === 'apple' ? appleUrl : playUrl)">Copy</el-button>
            </div>
            <div v-if="i.key === 'play'" class="d">Replace YOUR_PLAY_PUSH_TOKEN with the PLAY_PUSH_TOKEN secret you set for the function.</div>
          </div>
        </div>
        <el-button v-if="i.help && i.state !== 'ok'" size="small" text type="primary" @click="open = open === i.key ? null : i.key">{{ open === i.key ? "Hide" : "How" }}</el-button>
        <el-button v-if="i.tab && i.action && i.state !== 'ok'" size="small" @click="emit('goto', i.tab)">{{ i.action }}</el-button>
      </div>
    </el-card>
    <p class="muted foot">Checks read what the backend has actually received, so a green tick means it worked, not just that a field is filled in. Re-check after each step.</p>
  </div>
</template>

<style scoped>
.top, .grp { margin-bottom: 16px; }
.head { display: flex; align-items: center; gap: 20px; }
.head h3 { margin: 0 0 6px; }
.grow { flex: 1; min-width: 0; }
.muted { color: var(--sh-muted); font-size: 13.5px; margin: 0; line-height: 1.5; }
.blurb { color: var(--sh-muted); font-size: 13px; margin-left: 6px; }
.row { display: flex; align-items: flex-start; gap: 12px; padding: 12px 0; border-top: 1px solid var(--sh-border); }
.row:first-child { border-top: none; padding-top: 4px; }
.dot { flex: none; width: 24px; height: 24px; border-radius: 50%; display: grid; place-items: center; font-size: 13px; font-weight: 700; border: 2px solid var(--sh-border); color: var(--sh-muted); box-sizing: border-box; }
.ok .dot { background: #16b394; border-color: #16b394; color: #fff; }
.warn .dot { background: #f5a623; border-color: #f5a623; color: #fff; }
.todo .dot { border-color: var(--sh-accent); }
.t { font-weight: 600; font-size: 14px; }
.d { color: var(--sh-muted); font-size: 13px; margin-top: 2px; line-height: 1.5; }
.na .t, .later .t { color: var(--sh-muted); font-weight: 500; }
.help { margin-top: 10px; padding: 10px 12px; border-radius: 9px; background: var(--sh-hover); font-size: 13px; line-height: 1.5; }
.url { display: flex; gap: 8px; margin-top: 8px; }
.foot { margin-top: 4px; }
</style>
