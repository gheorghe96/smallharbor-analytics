<script setup lang="ts">
import { ref, computed, watch, onMounted } from "vue";
import Chart from "../components/Chart.vue";
import { rpc } from "../api";
import { env } from "../env";

const props = defineProps<{ id: string; days: number }>();
const events = ref<any[]>([]);
const screens = ref<any[]>([]);
const selected = ref<string>("");
const trend = ref<any[]>([]);
const keys = ref<any[]>([]);
const key = ref("");
const breakdown = ref<any[]>([]);

async function load() {
  const a = { p_app: props.id, p_env: env.value, p_days: props.days };
  events.value = await rpc("analytics_top_events", a);
  screens.value = await rpc("analytics_top_screens", a);
  if (selected.value) await loadEvent();
}
async function pick(name: string) { selected.value = name; key.value = ""; breakdown.value = []; await loadEvent(); }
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
onMounted(load);
watch([() => props.days, env], load);
watch(key, loadBreakdown);

const trendOption = computed(() => ({
  tooltip: { trigger: "axis" }, legend: { data: ["Events", "Unique users"] },
  grid: { left: 40, right: 16, top: 36, bottom: 24 },
  xAxis: { type: "category", data: trend.value.map((d) => d.day.slice(5)) },
  yAxis: { type: "value", minInterval: 1 },
  series: [
    { name: "Events", type: "bar", data: trend.value.map((d) => d.total) },
    { name: "Unique users", type: "line", smooth: true, data: trend.value.map((d) => d.users) },
  ],
}));
</script>

<template>
  <el-card v-if="selected" style="margin-bottom: 16px">
    <template #header>
      <div style="display: flex; align-items: center; gap: 12px">
        <span style="flex: 1"><b>{{ selected }}</b> over time</span>
        <el-select v-model="key" placeholder="Break down by property…" clearable style="width: 240px" size="small">
          <el-option v-for="k in keys" :key="k.key" :value="k.key" :label="`${k.key} (${k.events})`" />
        </el-select>
        <el-button link @click="selected = ''">Close</el-button>
      </div>
    </template>
    <Chart :option="trendOption" :height="240" />
    <el-table v-if="key" :data="breakdown" size="small" style="margin-top: 8px" max-height="260">
      <el-table-column prop="value" :label="key" /><el-table-column prop="total" label="Events" width="100" /><el-table-column prop="users" label="Users" width="90" />
    </el-table>
    <p v-else-if="!keys.length" class="hint">This event has no properties.</p>
  </el-card>
  <el-row :gutter="16">
    <el-col :md="12" :xs="24"><el-card header="Events (click one to explore)">
      <el-table :data="events" size="small" max-height="460" @row-click="(r: any) => pick(r.name)" style="cursor: pointer" highlight-current-row>
        <el-table-column prop="name" label="Event" /><el-table-column prop="total" label="Count" width="90" /><el-table-column prop="users" label="Users" width="80" />
      </el-table>
    </el-card></el-col>
    <el-col :md="12" :xs="24"><el-card header="Screens (click one to explore)">
      <el-table :data="screens" size="small" max-height="460" @row-click="(r: any) => pick(r.screen)" style="cursor: pointer" highlight-current-row>
        <el-table-column prop="screen" label="Screen" /><el-table-column prop="views" label="Views" width="90" /><el-table-column prop="users" label="Users" width="80" />
      </el-table>
    </el-card></el-col>
  </el-row>
</template>
