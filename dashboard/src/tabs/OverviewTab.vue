<script setup lang="ts">
import { ref, computed, watch, onMounted } from "vue";
import Chart from "../components/Chart.vue";
import { rpc, pct } from "../api";
import { env } from "../env";

const props = defineProps<{ id: string; days: number }>();
const summary = ref<any>(null);
const sticky = ref<any[]>([]);
const daily = ref<any[]>([]);
const dim = ref("platform");
const breakdown = ref<any[]>([]);

async function load() {
  const a = { p_app: props.id, p_env: env.value };
  summary.value = (await rpc("analytics_app_summary", a))[0];
  daily.value = await rpc("analytics_daily_stats", { ...a, p_days: props.days });
  sticky.value = await rpc("analytics_stickiness", { ...a, p_days: props.days });
  await loadBreakdown();
}
async function loadBreakdown() {
  breakdown.value = await rpc("analytics_user_breakdown", { p_app: props.id, p_env: env.value, p_dim: dim.value, p_days: props.days });
}
onMounted(load);
watch([() => props.days, env], load);
watch(dim, loadBreakdown);

const stickiness = computed(() => summary.value ? pct(summary.value.dau, summary.value.mau) : 0);
const chartOption = computed(() => ({
  tooltip: { trigger: "axis" }, legend: { data: ["DAU", "WAU", "MAU", "New users"] },
  grid: { left: 40, right: 16, top: 36, bottom: 24 },
  xAxis: { type: "category", data: sticky.value.map((d) => d.day.slice(5)) },
  yAxis: { type: "value", minInterval: 1 },
  series: [
    { name: "New users", type: "bar", data: daily.value.map((d) => d.new_users), itemStyle: { opacity: 0.5 } },
    { name: "DAU", type: "line", smooth: true, data: sticky.value.map((d) => d.dau), areaStyle: { opacity: 0.1 } },
    { name: "WAU", type: "line", smooth: true, data: sticky.value.map((d) => d.wau) },
    { name: "MAU", type: "line", smooth: true, data: sticky.value.map((d) => d.mau) },
  ],
}));
const pieOption = computed(() => ({
  tooltip: { trigger: "item" },
  series: [{ type: "pie", radius: ["45%", "72%"], label: { formatter: "{b}: {c}" }, data: breakdown.value.map((b) => ({ name: b.label, value: b.users })) }],
}));
</script>

<template>
  <div v-if="summary" class="kpis">
    <div class="kpi"><div class="v">{{ summary.total_users }}</div><div class="l">Total users</div></div>
    <div class="kpi"><div class="v">{{ summary.new_today }}</div><div class="l">New today</div></div>
    <div class="kpi"><div class="v">{{ summary.dau }}</div><div class="l">DAU (24h)</div></div>
    <div class="kpi"><div class="v">{{ summary.wau }}</div><div class="l">WAU (7d)</div></div>
    <div class="kpi"><div class="v">{{ summary.mau }}</div><div class="l">MAU (30d)</div></div>
    <div class="kpi"><div class="v">{{ stickiness }}%</div><div class="l">Stickiness DAU/MAU</div></div>
    <div class="kpi"><div class="v">{{ summary.events_today }}</div><div class="l">Events today</div></div>
  </div>
  <el-card style="margin-bottom: 16px"><Chart :option="chartOption" /></el-card>
  <el-card>
    <template #header>
      <div style="display: flex; align-items: center; gap: 12px">
        <span style="flex: 1">Active users by</span>
        <el-radio-group v-model="dim" size="small">
          <el-radio-button value="platform">Platform</el-radio-button>
          <el-radio-button value="app_version">App version</el-radio-button>
          <el-radio-button value="country">Country</el-radio-button>
          <el-radio-button value="os_version">OS version</el-radio-button>
          <el-radio-button value="device_model">Device</el-radio-button>
          <el-radio-button value="locale">Locale</el-radio-button>
        </el-radio-group>
      </div>
    </template>
    <el-row :gutter="16">
      <el-col :md="12" :xs="24"><Chart :option="pieOption" :height="260" /></el-col>
      <el-col :md="12" :xs="24">
        <el-table :data="breakdown" size="small" max-height="260"><el-table-column prop="label" label="Value" /><el-table-column prop="users" label="Users" width="90" /></el-table>
      </el-col>
    </el-row>
  </el-card>
</template>
