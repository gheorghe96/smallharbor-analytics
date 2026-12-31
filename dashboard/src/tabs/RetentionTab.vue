<script setup lang="ts">
import { ref, computed, watch, onMounted } from "vue";
import Chart from "../components/Chart.vue";
import { rpc, pct, downloadCsv } from "../api";
import { xAxis, gradient, PALETTE } from "../theme";
import { env } from "../env";

const props = defineProps<{ id: string; days: number }>();
const rows = ref<any[]>([]);
const event = ref("");
const options = ref<string[]>([]);
const mode = ref<"exact" | "after">("exact");
const cohort = ref<"day" | "week">("day");

// Day cohorts look at days 1/3/7/14/30; week cohorts at weeks 1/2/4/8/12 after the first day.
const offsets = computed(() => (cohort.value === "week" ? [7, 14, 28, 56, 84] : [1, 3, 7, 14, 30]));
const span = computed(() => (mode.value === "after" ? 3650 : cohort.value === "week" ? 7 : 1));
const cols = computed(() => offsets.value.map((n, i) => ({ k: "r" + (i + 1), n, l: cohort.value === "week" ? `Week ${n / 7}` : `Day ${n}` })));

async function loadOptions() {
  const a = { p_app: props.id, p_env: env.value, p_days: 90 };
  const [ev, sc] = await Promise.all([rpc("analytics_top_events", a), rpc("analytics_top_screens", a)]);
  options.value = [...new Set([...ev.map((e) => e.name), ...sc.map((s) => s.screen)])].filter(Boolean);
}
async function load() {
  rows.value = await rpc("analytics_retention", {
    p_app: props.id, p_env: env.value, p_days: Math.max(props.days, cohort.value === "week" ? 90 : 14),
    p_event: event.value || null, p_offsets: offsets.value, p_span: span.value, p_cohort: cohort.value,
  });
}
onMounted(() => { loadOptions(); load(); });
watch([() => props.days, env, event, mode, cohort], load);
watch(env, loadOptions);

const age = (day: string) => Math.floor((Date.now() - new Date(day + "T00:00:00").getTime()) / 86400000);
// A cohort only counts toward a column once the whole window it measures has passed.
const mature = (r: any, n: number) => age(r.cohort_day) > n + (cohort.value === "week" ? 6 : 0) + (span.value === 3650 ? 0 : span.value - 1);
const cell = (r: any, c: any) => (mature(r, c.n) && r.size > 0 ? pct(r[c.k], r.size) : null);
const avg = computed(() => cols.value.map((c) => {
  const eligible = rows.value.filter((r) => mature(r, c.n));
  const size = eligible.reduce((a, r) => a + Number(r.size), 0);
  return size ? pct(eligible.reduce((a, r) => a + Number(r[c.k]), 0), size) : null;
}));
const exportCsv = () => downloadCsv("retention", rows.value.map((r) => ({ cohort: r.cohort_day, users: r.size, ...Object.fromEntries(cols.value.map((c) => [c.l, cell(r, c) ?? ""])) })));
const total = computed(() => rows.value.reduce((a, r) => a + Number(r.size), 0));
const shade = (v: number | null) => (v == null ? "" : `background: rgba(91,108,255,${Math.min(0.12 + (v / 100) * 1.05, 0.95)}); color: ${v >= 55 ? "#fff" : "var(--sh-text)"}`);
const chartOption = computed(() => ({
  tooltip: { trigger: "axis", valueFormatter: (v: any) => (v == null ? "–" : v + "%") },
  grid: { left: 40, right: 20, top: 24, bottom: 24 },
  xAxis: { ...xAxis(cols.value.map((c) => c.l)), boundaryGap: false },
  yAxis: { type: "value", max: 100, axisLabel: { formatter: "{value}%", color: "#8a94a6", fontSize: 11 }, splitLine: { lineStyle: { type: "dashed", color: "#8a94a633" } } },
  series: [{ type: "line", smooth: true, symbolSize: 8, lineStyle: { width: 3 }, data: avg.value, label: { show: true, formatter: "{c}%", position: "top" }, areaStyle: { color: gradient(PALETTE[0]) } }],
}));
</script>

<template>
  <el-card style="margin-bottom: 16px">
    <div class="ctl">
      <div class="f"><label>Came back by doing</label>
        <el-select v-model="event" clearable filterable placeholder="Any event" style="width: 230px"><el-option v-for="o in options" :key="o" :value="o" :label="o" /></el-select></div>
      <div class="f"><label>Counted as back</label>
        <el-select v-model="mode" style="width: 210px"><el-option value="exact" :label="cohort === 'week' ? 'During that week' : 'On exactly that day'" /><el-option value="after" label="On that day or any later" /></el-select></div>
      <div class="f"><label>Cohorts by</label>
        <el-radio-group v-model="cohort"><el-radio-button value="day">Day</el-radio-button><el-radio-button value="week">Week</el-radio-button></el-radio-group></div>
      <span style="flex: 1" /><el-button :disabled="!rows.length" @click="exportCsv">Export CSV</el-button>
    </div>
  </el-card>
  <div class="grid2" style="grid-template-columns: 1.2fr 1fr">
    <el-card>
      <template #header>Retention curve</template>
      <Chart :option="chartOption" :height="240" />
      <p class="hint" style="margin-top: 4px">Share of new users who came back {{ mode === "after" ? "on day N or later" : cohort === "week" ? "during week N" : "on exactly day N" }}{{ event ? ` and did “${event}”` : "" }}, averaged over all cohorts old enough to measure.</p>
    </el-card>
    <el-card>
      <template #header>Summary</template>
      <div class="sum">
        <div v-for="(c, i) in cols" :key="c.k" class="sum-row">
          <span>{{ c.l }}</span>
          <div class="meter"><div :style="{ width: (avg[i] ?? 0) + '%' }" /></div>
          <b>{{ avg[i] == null ? "–" : avg[i] + "%" }}</b>
        </div>
        <div class="muted" style="font-size: 12px; margin-top: 8px">{{ total }} users across {{ rows.length }} cohorts</div>
      </div>
    </el-card>
  </div>

  <el-card :header="cohort === 'week' ? 'Cohorts by first-seen week' : 'Cohorts by first-seen day'">
    <div style="overflow-x: auto">
      <table class="cohort">
        <thead><tr><th>Cohort</th><th>Users</th><th v-for="c in cols" :key="c.k">{{ c.l }}</th></tr></thead>
        <tbody>
          <tr class="avg"><td>Average</td><td>{{ total }}</td>
            <td v-for="(c, i) in cols" :key="c.k"><span class="cellv" :style="shade(avg[i])">{{ avg[i] == null ? "–" : avg[i] + "%" }}</span></td></tr>
          <tr v-for="r in rows" :key="r.cohort_day">
            <td>{{ r.cohort_day }}</td><td>{{ r.size }}</td>
            <td v-for="c in cols" :key="c.k"><span v-if="cell(r, c) != null" class="cellv" :style="shade(cell(r, c))">{{ cell(r, c) }}%</span></td>
          </tr>
        </tbody>
      </table>
    </div>
    <p class="hint">A cohort fills in as time passes. {{ event ? `Only “${event}” counts as coming back.` : "Any event counts as coming back." }}</p>
  </el-card>
</template>

<style scoped>
.ctl { display: flex; gap: 16px; flex-wrap: wrap; align-items: flex-end; }
.f { display: flex; flex-direction: column; gap: 4px; }
.f label { font-size: 12px; color: var(--sh-muted); }
.sum { display: flex; flex-direction: column; gap: 14px; padding-top: 4px; }
.sum-row { display: grid; grid-template-columns: 56px 1fr 48px; align-items: center; gap: 12px; font-size: 13px; }
.sum-row b { text-align: right; font-variant-numeric: tabular-nums; }
.meter { height: 8px; background: var(--sh-hover); border-radius: 99px; overflow: hidden; }
.meter div { height: 100%; background: var(--sh-accent); border-radius: 99px; }
.cohort { width: 100%; border-collapse: separate; border-spacing: 3px; font-size: 13px; }
.cohort th { font-size: 11.5px; text-transform: uppercase; letter-spacing: .05em; color: var(--sh-muted); font-weight: 600; padding: 6px 10px; }
.cohort td { padding: 0; text-align: center; font-variant-numeric: tabular-nums; }
.cohort td:first-child, .cohort td:nth-child(2) { padding: 7px 10px; }
.cohort td:first-child, .cohort th:first-child { text-align: left; }
.cellv { display: block; padding: 7px 10px; border-radius: 7px; font-weight: 500; }
.cohort tr.avg td { font-weight: 650; }
@media (max-width: 900px) { .grid2 { grid-template-columns: 1fr !important; } }
</style>
