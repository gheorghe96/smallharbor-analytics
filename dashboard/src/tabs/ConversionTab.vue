<script setup lang="ts">
import { ref, computed, watch, onMounted } from "vue";
import Chart from "../components/Chart.vue";
import KpiCard from "../components/KpiCard.vue";
import { rpc, dur, downloadCsv } from "../api";
import { xAxis, yAxis, PALETTE } from "../theme";
import { env } from "../env";

const props = defineProps<{ id: string; days: number }>();
const stored = (k: string, d: string) => localStorage.getItem(k) || d;
const steps = ref<string[]>(stored("sh-conv-steps", "first_open, paywall_shown, paywall_plan_selected, purchase_started, purchase").split(",").map((s) => s.trim()).filter(Boolean));
const paywall = ref(stored("sh-conv-paywall", "paywall_shown"));
const buy = ref<string[]>(stored("sh-conv-buy", "purchase, trial_started").split(",").map((s) => s.trim()).filter(Boolean));
const windowHours = ref(168);
const options = ref<string[]>([]);
const funnel = ref<any[]>([]);
const times = ref<any[]>([]);
const exits = ref<any[]>([]);
const paths = ref<any[]>([]);
const dim = ref("platform");
const split = ref<any[]>([]);
const pwTrend = ref<any[]>([]);
const buyTrend = ref<any[]>([]);
const loading = ref(false);

async function loadOptions() {
  const a = { p_app: props.id, p_env: env.value, p_days: 90 };
  const [ev, sc] = await Promise.all([rpc("analytics_top_events", a), rpc("analytics_top_screens", a)]);
  options.value = [...new Set([...ev.map((e) => e.name), ...sc.map((s) => s.screen)])].filter(Boolean);
}
async function load() {
  localStorage.setItem("sh-conv-steps", steps.value.join(", ")); localStorage.setItem("sh-conv-paywall", paywall.value); localStorage.setItem("sh-conv-buy", buy.value.join(", "));
  loading.value = true;
  const a = { p_app: props.id, p_env: env.value, p_days: props.days };
  const [f, t, x, p, a1, a2] = await Promise.all([
    steps.value.length >= 2 ? rpc("analytics_funnel_ordered", { ...a, p_steps: steps.value, p_window_hours: windowHours.value }) : Promise.resolve([]),
    rpc("analytics_conversion_times", { ...a, p_paywall: paywall.value, p_buy: buy.value }),
    rpc("analytics_paywall_exits", { ...a, p_paywall: paywall.value, p_buy: buy.value }),
    rpc("analytics_paths", { ...a, p_event: paywall.value }),
    rpc("analytics_event_trend", { ...a, p_name: paywall.value }),
    buy.value[0] ? rpc("analytics_event_trend", { ...a, p_name: buy.value[0] }) : Promise.resolve([]),
  ]);
  funnel.value = f; times.value = t; exits.value = x; paths.value = p; pwTrend.value = a1; buyTrend.value = a2;
  await loadSplit();
  loading.value = false;
}
async function loadSplit() {
  split.value = steps.value.length >= 2
    ? await rpc("analytics_funnel_breakdown", { p_app: props.id, p_env: env.value, p_days: props.days, p_steps: steps.value, p_dim: dim.value, p_window_hours: windowHours.value })
    : [];
}
onMounted(() => { loadOptions(); load(); });
watch([() => props.days, env, windowHours, steps, paywall, buy], load, { deep: true });
watch(dim, loadSplit);
watch(env, loadOptions);

const tt = (m: string) => times.value.find((r) => r.metric === m);
const rows = computed(() => funnel.value.map((f, i) => {
  const users = Number(f.users), first = Number(funnel.value[0]?.users) || 0, before = i ? Number(funnel.value[i - 1].users) : users;
  return { name: f.name, users, i, width: first ? Math.max((users / first) * 100, users > 0 ? 2 : 0) : 0,
    fromFirst: first ? Math.round((users / first) * 1000) / 10 : 0, fromPrev: before ? Math.round((users / before) * 1000) / 10 : 0, lost: i ? before - users : 0 };
}));
const overall = computed(() => (rows.value.length ? rows.value[rows.value.length - 1].fromFirst : null));
const shown = computed(() => Number(tt("to_paywall")?.users ?? 0));
const bought = computed(() => Number(tt("to_purchase")?.users ?? 0));
const lostUsers = computed(() => exits.value.reduce((a, r) => a + Number(r.users), 0));
const maxExit = computed(() => Math.max(...exits.value.map((r) => Number(r.users)), 1));
const maxPath = computed(() => Math.max(...paths.value.map((r) => Number(r.users)), 1));

// the split table: one row per group, users at each step, and first → last
const groups = computed(() => {
  const by = new Map<string, any[]>();
  for (const r of split.value) { if (!by.has(r.label)) by.set(r.label, []); by.get(r.label)!.push(r); }
  return [...by.entries()].map(([label, rs]) => {
    rs.sort((a, b) => a.step - b.step);
    const first = Number(rs[0]?.users) || 0, last = Number(rs[rs.length - 1]?.users) || 0;
    return { label, steps: rs.map((r) => Number(r.users)), first, last, rate: first ? Math.round((last / first) * 1000) / 10 : 0 };
  }).sort((a, b) => b.first - a.first);
});

const trendOption = computed(() => ({
  tooltip: { trigger: "axis" }, legend: { right: 0, data: ["Saw paywall", "Bought"] },
  grid: { left: 36, right: 8, top: 32, bottom: 24 },
  xAxis: xAxis(pwTrend.value.map((d) => d.day.slice(5))), yAxis: yAxis(),
  series: [
    { name: "Saw paywall", type: "bar", barMaxWidth: 22, itemStyle: { borderRadius: [5, 5, 0, 0], color: PALETTE[0], opacity: .85 }, data: pwTrend.value.map((d) => d.users) },
    { name: "Bought", type: "line", smooth: true, symbol: "none", lineStyle: { width: 2.5 }, data: buyTrend.value.map((d) => d.users) },
  ],
}));
const hues = ["#5b6cff", "#6f7dff", "#16b394", "#f5a524", "#ef5b7b", "#9b6bff"];
const exportSplit = () => downloadCsv("conversion-by-" + dim.value, groups.value.map((g) => ({ [dim.value]: g.label, ...Object.fromEntries(steps.value.map((s, i) => [s, g.steps[i] ?? 0])), conversion_pct: g.rate })));
</script>

<template>
  <el-card style="margin-bottom: 16px">
    <div class="builder">
      <div class="f"><label>Paywall event</label>
        <el-select v-model="paywall" filterable allow-create default-first-option style="width: 210px"><el-option v-for="o in options" :key="o" :value="o" :label="o" /></el-select></div>
      <div class="f"><label>Counts as bought</label>
        <el-select v-model="buy" multiple filterable allow-create default-first-option style="width: 280px"><el-option v-for="o in options" :key="o" :value="o" :label="o" /></el-select></div>
      <div class="f"><label>Window</label>
        <el-select v-model="windowHours" style="width: 140px"><el-option :value="1" label="1 hour" /><el-option :value="24" label="1 day" /><el-option :value="168" label="7 days" /><el-option :value="720" label="30 days" /></el-select></div>
    </div>
    <div class="builder" style="margin-top: 10px">
      <div class="f" style="flex: 1"><label>Funnel steps, in order</label>
        <el-select v-model="steps" multiple filterable allow-create default-first-option collapse-tags-tooltip :max-collapse-tags="8" style="width: 100%"><el-option v-for="o in options" :key="o" :value="o" :label="o" /></el-select></div>
    </div>
  </el-card>

  <div class="kpis" v-loading="loading">
    <KpiCard label="Saw the paywall" :value="shown" :sub="`new users, last ${days} days`" />
    <KpiCard label="Bought" :value="bought" accent="#16b394" :sub="shown ? `${Math.round((bought / shown) * 1000) / 10}% of those who saw it` : 'no paywall views'" />
    <KpiCard label="Left without buying" :value="lostUsers" accent="#ef5b7b" bad-up :sub="'saw it, never bought'" />
    <KpiCard label="Install → paywall" :value="dur(tt('to_paywall')?.p50_seconds)" accent="#f5a524" :sub="`median · 90% within ${dur(tt('to_paywall')?.p90_seconds)}`" />
    <KpiCard label="Install → purchase" :value="dur(tt('to_purchase')?.p50_seconds)" accent="#9b6bff" :sub="`median · 90% within ${dur(tt('to_purchase')?.p90_seconds)}`" />
    <KpiCard label="Overall" :value="overall == null ? '–' : overall + '%'" accent="#2bb3e8" sub="first step → last step" />
  </div>

  <div class="grid2">
    <el-card>
      <template #header><div class="card-head"><span class="grow">Funnel</span></div></template>
      <el-empty v-if="steps.length < 2" description="Add at least two steps" :image-size="64" />
      <div v-else class="steps">
        <div v-for="r in rows" :key="r.name + r.i" class="step">
          <div class="meta"><span class="idx">{{ r.i + 1 }}</span><span class="nm">{{ r.name }}</span><span class="us"><b>{{ r.users }}</b> users</span></div>
          <div class="track"><div class="bar" :style="{ width: r.width + '%', background: hues[r.i % hues.length] }" /></div>
          <div class="foot"><span>{{ r.fromFirst }}% of first step</span><span v-if="r.i" :class="{ bad: r.fromPrev < 40 }">{{ r.fromPrev }}% from previous · <b>{{ r.lost }}</b> dropped</span></div>
        </div>
      </div>
    </el-card>
    <el-card>
      <template #header><div class="card-head"><span class="grow">Paywall views and purchases per day</span></div></template>
      <Chart :option="trendOption" :height="300" />
    </el-card>
  </div>

  <div class="grid2">
    <el-card>
      <template #header><div class="card-head"><span class="grow">Where they went after the paywall</span><span class="muted" style="font-size: 12px">users who never bought</span></div></template>
      <div class="barlist">
        <div v-for="e in exits" :key="e.next_step" class="row"><div class="fill" :style="{ width: (Number(e.users) / maxExit) * 100 + '%' }" /><span class="t">{{ e.next_step }}</span><span class="n">{{ e.users }}</span></div>
        <div v-if="!exits.length" class="muted" style="padding: 24px 0; text-align: center">Nobody left the paywall in this period</div>
      </div>
      <p class="hint">The very next event after a user first saw the paywall. “No further activity” means the app was closed or backgrounded right there.</p>
    </el-card>
    <el-card>
      <template #header><div class="card-head"><span class="grow">What happens after <code>{{ paywall }}</code></span><span class="muted" style="font-size: 12px">next step within 30 min, everyone</span></div></template>
      <div class="barlist">
        <div v-for="e in paths" :key="e.next_step" class="row"><div class="fill" :style="{ width: (Number(e.users) / maxPath) * 100 + '%' }" /><span class="t">{{ e.next_step }}</span><span class="n">{{ e.users }}</span></div>
        <div v-if="!paths.length" class="muted" style="padding: 24px 0; text-align: center">No data yet</div>
      </div>
    </el-card>
  </div>

  <el-card>
    <template #header>
      <div class="card-head">
        <span class="grow">Conversion by</span>
        <el-select v-model="dim" size="small" style="width: 150px">
          <el-option value="platform" label="Platform" /><el-option value="country" label="Country" /><el-option value="app_version" label="App version" />
          <el-option value="os_version" label="OS version" /><el-option value="device_model" label="Device" /><el-option value="locale" label="Locale" /><el-option value="cohort_week" label="Install week" />
        </el-select>
        <el-button size="small" :disabled="!groups.length" @click="exportSplit">Export CSV</el-button>
      </div>
    </template>
    <el-table :data="groups" size="small" empty-text="No data yet">
      <el-table-column prop="label" :label="dim" min-width="130" />
      <el-table-column v-for="(s, i) in steps" :key="s" :label="s" min-width="110"><template #default="{ row }">{{ row.steps[i] ?? 0 }}</template></el-table-column>
      <el-table-column label="First → last" width="120"><template #default="{ row }"><b>{{ row.rate }}%</b></template></el-table-column>
    </el-table>
    <p class="hint">Same ordered funnel, split by a user attribute. Only the biggest eight groups are shown. A group that converts far below the rest is where to look first (a version with a broken paywall, a country with no local price).</p>
  </el-card>
</template>

<style scoped>
.builder { display: flex; gap: 16px; flex-wrap: wrap; align-items: flex-end; }
.f { display: flex; flex-direction: column; gap: 4px; }
.f label { font-size: 12px; color: var(--sh-muted); }
.steps { display: flex; flex-direction: column; gap: 16px; }
.meta { display: flex; align-items: center; gap: 10px; margin-bottom: 6px; font-size: 14px; }
.idx { width: 22px; height: 22px; border-radius: 7px; background: var(--sh-hover); display: grid; place-items: center; font-size: 12px; font-weight: 600; color: var(--sh-muted); }
.nm { font-weight: 600; flex: 1; min-width: 0; overflow: hidden; text-overflow: ellipsis; }
.us { color: var(--sh-muted); font-variant-numeric: tabular-nums; }
.us b { color: var(--sh-text); font-size: 16px; }
.track { height: 28px; background: var(--sh-hover); border-radius: 9px; overflow: hidden; }
.bar { height: 100%; border-radius: 9px; transition: width .5s cubic-bezier(.2, .8, .2, 1); }
.foot { display: flex; justify-content: space-between; gap: 12px; font-size: 12px; color: var(--sh-muted); margin-top: 5px; }
.foot .bad { color: #e0436a; }
</style>
