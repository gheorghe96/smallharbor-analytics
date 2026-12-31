<script setup lang="ts">
import { ref, computed, watch, onMounted } from "vue";
import Chart from "../components/Chart.vue";
import { rpc, compact, downloadCsv } from "../api";
import { supabase } from "../supabase";
import { xAxis, yAxis, PALETTE } from "../theme";
import { env } from "../env";

const props = defineProps<{ id: string; days: number }>();
const events = ref<any[]>([]);
const screens = ref<any[]>([]);
const selected = ref<string>("");
const trend = ref<any[]>([]);
const keys = ref<any[]>([]);
const key = ref("");
const breakdown = ref<any[]>([]);
const q = ref("");
const defs = ref<Record<string, any>>({});
const showHidden = ref(false);
async function loadDefs() {
  const { data } = await supabase.from("analytics_event_defs").select("*").eq("app_id", props.id);
  defs.value = Object.fromEntries((data ?? []).map((d: any) => [d.name, d]));
}
async function setDef(name: string, patch: Record<string, unknown>) {
  const next = { app_id: props.id, name, label: defs.value[name]?.label ?? null, is_key: defs.value[name]?.is_key ?? false, hidden: defs.value[name]?.hidden ?? false, ...patch };
  const { error } = await supabase.from("analytics_event_defs").upsert(next);
  if (!error) defs.value = { ...defs.value, [name]: next };
}
const nameOf = (n: string) => defs.value[n]?.label || n;

async function load() {
  const a = { p_app: props.id, p_env: env.value, p_days: props.days };
  [events.value, screens.value] = await Promise.all([rpc("analytics_top_events", a), rpc("analytics_top_screens", a)]);
  if (selected.value) await loadEvent();
}
async function pick(name: string) { selected.value = name; key.value = ""; breakdown.value = []; await loadEvent(); window.scrollTo({ top: 0, behavior: "smooth" }); }
async function loadEvent() {
  const a = { p_app: props.id, p_env: env.value, p_days: props.days, p_name: selected.value };
  trend.value = await rpc("analytics_event_trend", a);
  keys.value = await rpc("analytics_event_props", a);
  if (key.value) await loadBreakdown();
}
async function loadBreakdown() {
  breakdown.value = key.value
    ? await rpc("analytics_event_breakdown", { p_app: props.id, p_env: env.value, p_days: props.days, p_name: selected.value, p_key: key.value })
    : [];
}
onMounted(() => { load(); loadDefs(); });
watch([() => props.days, env], load);
watch(key, loadBreakdown);

const f = (s: string) => (r: any) => !q.value || String(r[s]).toLowerCase().includes(q.value.toLowerCase());
const evShown = computed(() => events.value.filter(f("name")).filter((e) => showHidden.value || !defs.value[e.name]?.hidden)
  .sort((a, b) => Number(!!defs.value[b.name]?.is_key) - Number(!!defs.value[a.name]?.is_key)));
const hiddenCount = computed(() => events.value.filter((e) => defs.value[e.name]?.hidden).length);
const scShown = computed(() => screens.value.filter(f("screen")));
const maxE = computed(() => Math.max(...events.value.map((e) => Number(e.total)), 1));
const maxS = computed(() => Math.max(...screens.value.map((e) => Number(e.views)), 1));
const maxB = computed(() => Math.max(...breakdown.value.map((e) => Number(e.total)), 1));
const totalSel = computed(() => trend.value.reduce((a, d) => a + Number(d.total), 0));

const trendOption = computed(() => ({
  tooltip: { trigger: "axis" }, legend: { right: 0, data: ["Events", "Unique users"] },
  grid: { left: 36, right: 8, top: 32, bottom: 24 },
  xAxis: xAxis(trend.value.map((d) => d.day.slice(5))), yAxis: yAxis(),
  series: [
    { name: "Events", type: "bar", barMaxWidth: 22, itemStyle: { borderRadius: [5, 5, 0, 0], color: PALETTE[0], opacity: 0.85 }, data: trend.value.map((d) => d.total) },
    { name: "Unique users", type: "line", smooth: true, symbol: "none", lineStyle: { width: 2.5 }, data: trend.value.map((d) => d.users) },
  ],
}));
</script>

<template>
  <el-card v-if="selected" style="margin-bottom: 16px">
    <template #header>
      <div class="card-head">
        <span class="grow"><code>{{ selected }}</code> <span class="muted" style="font-weight: 400">· {{ compact(totalSel) }} in {{ days }} days</span></span>
        <el-select v-model="key" placeholder="Break down by property…" clearable style="width: 240px" size="small">
          <el-option v-for="k in keys" :key="k.key" :value="k.key" :label="`${k.key} (${k.events})`" />
        </el-select>
        <el-button size="small" @click="selected = ''">Close</el-button>
      </div>
    </template>
    <Chart :option="trendOption" :height="240" />
    <div v-if="key" class="barlist" style="margin-top: 12px">
      <div class="muted" style="font-size: 12px; margin: 0 10px 4px">{{ key }}</div>
      <div v-for="b in breakdown" :key="b.value" class="row">
        <div class="fill" :style="{ width: (Number(b.total) / maxB) * 100 + '%' }" /><span class="t">{{ b.value }}</span><span class="n">{{ b.total }} · {{ b.users }} users</span>
      </div>
    </div>
    <p v-else-if="!keys.length" class="hint">This event has no properties.</p>
  </el-card>

  <div style="margin-bottom: 12px; display: flex; gap: 12px; align-items: center; flex-wrap: wrap">
    <el-input v-model="q" placeholder="Search events and screens" clearable style="max-width: 320px" />
    <el-checkbox v-if="hiddenCount" v-model="showHidden">Show {{ hiddenCount }} hidden</el-checkbox>
    <span style="flex: 1" /><el-button :disabled="!events.length" @click="downloadCsv('events', events)">Export events CSV</el-button>
  </div>
  <div class="grid2">
    <el-card>
      <template #header><div class="card-head"><span class="grow">Events</span><span class="muted" style="font-size: 12px">click to explore</span></div></template>
      <div class="barlist" style="max-height: 520px; overflow: auto">
        <div v-for="e in evShown" :key="e.name" class="row click" :style="{ opacity: defs[e.name]?.hidden ? .5 : 1 }" @click="pick(e.name)">
          <div class="fill" :style="{ width: (Number(e.total) / maxE) * 100 + '%' }" />
          <span class="t"><span class="star" :class="{ on: defs[e.name]?.is_key }" title="Mark as a key event" @click.stop="setDef(e.name, { is_key: !defs[e.name]?.is_key })">★</span>{{ nameOf(e.name) }}<span v-if="defs[e.name]?.label" class="muted"> · {{ e.name }}</span></span>
          <span class="n">{{ compact(Number(e.total)) }} · {{ e.users }} users
            <span class="hide" :title="defs[e.name]?.hidden ? 'Show again' : 'Hide from this list'" @click.stop="setDef(e.name, { hidden: !defs[e.name]?.hidden })">{{ defs[e.name]?.hidden ? "show" : "hide" }}</span></span>
        </div>
        <div v-if="!evShown.length" class="muted" style="padding: 24px 0; text-align: center">No events</div>
      </div>
    </el-card>
    <el-card>
      <template #header><div class="card-head"><span class="grow">Screens</span><span class="muted" style="font-size: 12px">click to explore</span></div></template>
      <div class="barlist" style="max-height: 520px; overflow: auto">
        <div v-for="e in scShown" :key="e.screen" class="row click" @click="pick(e.screen)">
          <div class="fill" :style="{ width: (Number(e.views) / maxS) * 100 + '%' }" />
          <span class="t">{{ e.screen }}</span><span class="n">{{ compact(Number(e.views)) }} · {{ e.users }} users</span>
        </div>
        <div v-if="!scShown.length" class="muted" style="padding: 24px 0; text-align: center">No screens</div>
      </div>
    </el-card>
  </div>
</template>

<style scoped>
.star { color: var(--sh-muted); opacity: .35; margin-right: 6px; cursor: pointer; }
.star.on { color: #f5a524; opacity: 1; }
.star:hover { opacity: 1; }
.hide { margin-left: 8px; font-size: 11px; color: var(--sh-muted); opacity: 0; cursor: pointer; }
.row:hover .hide { opacity: 1; }
</style>
