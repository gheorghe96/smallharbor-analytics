<script setup lang="ts">
import { ref, computed, watch, onMounted } from "vue";
import Chart from "../components/Chart.vue";
import KpiCard from "../components/KpiCard.vue";
import { rpc, pct, sum, halves, change, compact } from "../api";
import { xAxis, yAxis, gradient, PALETTE } from "../theme";
import { env } from "../env";
import { supabase } from "../supabase";
import { marks, loadMarks, markLine } from "../marks";
import { rel } from "../api";

const props = defineProps<{ id: string; days: number }>();
const summary = ref<any>(null);
const sticky = ref<any[]>([]);
const daily = ref<any[]>([]);
const topEvents = ref<any[]>([]);
const dim = ref("platform");
const breakdown = ref<any[]>([]);
const metric = ref<"active" | "new">("active");
const health = ref<any>(null);
const unseen = ref(0);
const emit = defineEmits<{ (e: "goto", tab: string): void }>();
async function loadStatus() {
  const [h, a] = await Promise.all([
    supabase.rpc("analytics_sdk_health", { p_app: props.id, p_env: env.value }),
    supabase.from("analytics_alert_events").select("id", { count: "exact", head: true }).eq("app_id", props.id).eq("seen", false),
  ]);
  health.value = h.data; unseen.value = a.count ?? 0;
}
const silent = computed(() => health.value && (!health.value.last_event_at || Date.now() - new Date(health.value.last_event_at).getTime() > 6 * 3600 * 1000));

async function load() {
  const a = { p_app: props.id, p_env: env.value };
  const [s, d, st, te] = await Promise.all([
    rpc("analytics_app_summary", a),
    rpc("analytics_daily_stats", { ...a, p_days: props.days * 2 }), // 2× so we can compare with the previous period
    rpc("analytics_stickiness", { ...a, p_days: props.days }),
    rpc("analytics_top_events", { ...a, p_days: props.days }),
  ]);
  summary.value = s[0]; daily.value = d; sticky.value = st; topEvents.value = te.slice(0, 8);
  await loadBreakdown();
  loadStatus(); loadMarks(props.id, env.value);
}
async function loadBreakdown() {
  breakdown.value = await rpc("analytics_user_breakdown", { p_app: props.id, p_env: env.value, p_dim: dim.value, p_days: props.days });
}
onMounted(load);
watch([() => props.days, env], load);
watch(dim, loadBreakdown);

const parts = computed(() => halves(daily.value));
const cur = computed(() => parts.value[1]); const prev = computed(() => parts.value[0]);
const newUsers = computed(() => sum(cur.value, "new_users"));
const events = computed(() => sum(cur.value, "events"));
const stickiness = computed(() => (summary.value ? pct(summary.value.dau, summary.value.mau) : 0));
const maxBreak = computed(() => Math.max(...breakdown.value.map((b) => Number(b.users)), 1));
const maxEvt = computed(() => Math.max(...topEvents.value.map((b) => Number(b.total)), 1));

const chartOption = computed(() => {
  const labels = (metric.value === "active" ? sticky.value : cur.value).map((d) => d.day.slice(5));
  if (metric.value === "new") {
    return {
      tooltip: { trigger: "axis" }, grid: { left: 36, right: 8, top: 12, bottom: 24 },
      xAxis: xAxis(labels), yAxis: yAxis(),
      series: [{ name: "New users", type: "bar", barMaxWidth: 22, itemStyle: { borderRadius: [5, 5, 0, 0], color: PALETTE[0] }, data: cur.value.map((d) => d.new_users) }],
    };
  }
  void marks.value;
  return {
    tooltip: { trigger: "axis" }, legend: { right: 0, data: ["DAU", "WAU", "MAU"] },
    grid: { left: 36, right: 8, top: 32, bottom: 24 }, xAxis: xAxis(labels), yAxis: yAxis(),
    series: [
      { name: "MAU", type: "line", smooth: true, symbol: "none", lineStyle: { width: 2 }, markLine: markLine(labels), data: sticky.value.map((d) => d.mau) },
      { name: "WAU", type: "line", smooth: true, symbol: "none", lineStyle: { width: 2 }, data: sticky.value.map((d) => d.wau) },
      { name: "DAU", type: "line", smooth: true, symbol: "none", lineStyle: { width: 2.5 }, areaStyle: { color: gradient(PALETTE[0]) }, data: sticky.value.map((d) => d.dau) },
    ],
  };
});
</script>

<template>
  <div v-if="silent" class="banner bad" @click="emit('goto', 'data')">
    <b>No events for a while.</b> {{ health.last_event_at ? `The last one arrived ${rel(health.last_event_at)}.` : "Nothing has arrived yet." }} Check that the SDK is still sending. <u>Open data health</u>
  </div>
  <div v-if="unseen" class="banner warn" @click="emit('goto', 'alerts')"><b>{{ unseen }} new alert{{ unseen > 1 ? "s" : "" }}.</b> <u>Open alerts</u></div>
  <div v-if="summary" class="kpis">
    <KpiCard label="Total users" :value="compact(summary.total_users)" :sub="`${summary.new_today} new today`" />
    <KpiCard label="New users" :value="newUsers" :delta="change(newUsers, sum(prev, 'new_users'))" :spark="cur.map((d) => Number(d.new_users))" :sub="`last ${days} days`" />
    <KpiCard label="Daily active" :value="summary.dau" :spark="sticky.map((d) => Number(d.dau))" sub="last 24 hours" />
    <KpiCard label="Weekly active" :value="summary.wau" sub="last 7 days" accent="#16b394" />
    <KpiCard label="Monthly active" :value="summary.mau" :sub="`${stickiness}% stickiness (DAU/MAU)`" accent="#f5a524" />
    <KpiCard label="Events" :value="compact(events)" :delta="change(events, sum(prev, 'events'))" :spark="cur.map((d) => Number(d.events))" :sub="`last ${days} days`" accent="#9b6bff" />
  </div>

  <el-card style="margin-bottom: 16px">
    <template #header>
      <div class="card-head">
        <span class="grow">User activity</span>
        <el-radio-group v-model="metric" size="small">
          <el-radio-button value="active">Active users</el-radio-button>
          <el-radio-button value="new">New users</el-radio-button>
        </el-radio-group>
      </div>
    </template>
    <Chart :option="chartOption" :height="300" />
  </el-card>

  <div class="grid2">
    <el-card>
      <template #header>
        <div class="card-head">
          <span class="grow">Active users by</span>
          <el-select v-model="dim" size="small" style="width: 140px">
            <el-option value="platform" label="Platform" /><el-option value="app_version" label="App version" /><el-option value="country" label="Country" />
            <el-option value="os_version" label="OS version" /><el-option value="device_model" label="Device" /><el-option value="locale" label="Locale" />
          </el-select>
        </div>
      </template>
      <div class="barlist">
        <div v-for="b in breakdown.slice(0, 9)" :key="b.label" class="row">
          <div class="fill" :style="{ width: (Number(b.users) / maxBreak) * 100 + '%' }" />
          <span class="t">{{ b.label || "unknown" }}</span><span class="n">{{ b.users }}</span>
        </div>
        <div v-if="!breakdown.length" class="muted" style="padding: 24px 0; text-align: center">No data yet</div>
      </div>
    </el-card>
    <el-card>
      <template #header><div class="card-head"><span class="grow">Top events</span><span class="muted" style="font-size: 12px">last {{ days }} days</span></div></template>
      <div class="barlist">
        <div v-for="e in topEvents" :key="e.name" class="row">
          <div class="fill" :style="{ width: (Number(e.total) / maxEvt) * 100 + '%' }" />
          <span class="t">{{ e.name }}</span><span class="n">{{ compact(Number(e.total)) }} · {{ e.users }} users</span>
        </div>
        <div v-if="!topEvents.length" class="muted" style="padding: 24px 0; text-align: center">No events yet</div>
      </div>
    </el-card>
  </div>
</template>

<style scoped>
.banner { padding: 11px 14px; border-radius: 12px; margin-bottom: 12px; font-size: 13.5px; cursor: pointer; }
.banner.bad { background: rgba(239, 91, 123, .12); color: #c0304f; }
.banner.warn { background: rgba(245, 165, 36, .14); color: #9a6200; }
</style>
