<script setup lang="ts">
import { ref, computed, watch, onMounted } from "vue";
import Chart from "../components/Chart.vue";
import { rpc, pct } from "../api";
import { env } from "../env";

const props = defineProps<{ id: string; days: number }>();
const rows = ref<any[]>([]);
const cols = [{ k: "d1", n: 1, l: "Day 1" }, { k: "d3", n: 3, l: "Day 3" }, { k: "d7", n: 7, l: "Day 7" }, { k: "d14", n: 14, l: "Day 14" }, { k: "d30", n: 30, l: "Day 30" }];

async function load() {
  rows.value = await rpc("analytics_retention", { p_app: props.id, p_env: env.value, p_days: Math.max(props.days, 14) });
}
onMounted(load);
watch([() => props.days, env], load);

const age = (day: string) => Math.floor((Date.now() - new Date(day + "T00:00:00").getTime()) / 86400000);
// A cohort only counts toward a column once that day has fully passed.
const mature = (r: any, n: number) => age(r.cohort_day) > n;
const cell = (r: any, c: any) => (mature(r, c.n) && r.size > 0 ? pct(r[c.k], r.size) : null);
const avg = computed(() => cols.map((c) => {
  const eligible = rows.value.filter((r) => mature(r, c.n));
  const size = eligible.reduce((a, r) => a + Number(r.size), 0);
  return size ? pct(eligible.reduce((a, r) => a + Number(r[c.k]), 0), size) : null;
}));
const shade = (v: number | null) => v == null ? "" : `background: rgba(64,158,255,${Math.min(0.12 + v / 100, 0.85)}); color: ${v > 45 ? "#fff" : "inherit"}`;
const chartOption = computed(() => ({
  tooltip: { trigger: "axis", valueFormatter: (v: any) => (v == null ? "–" : v + "%") },
  grid: { left: 40, right: 20, top: 20, bottom: 24 },
  xAxis: { type: "category", data: cols.map((c) => c.l) },
  yAxis: { type: "value", max: 100, axisLabel: { formatter: "{value}%" } },
  series: [{ type: "line", smooth: true, data: avg.value, label: { show: true, formatter: "{c}%" }, areaStyle: { opacity: 0.12 } }],
}));
</script>

<template>
  <el-card style="margin-bottom: 16px" header="Average retention (share of new users who came back on exactly day N)">
    <Chart :option="chartOption" :height="220" />
  </el-card>
  <el-card header="Cohorts by first-seen day">
    <table class="cohort">
      <thead><tr><th>Cohort</th><th>Users</th><th v-for="c in cols" :key="c.k">{{ c.l }}</th></tr></thead>
      <tbody>
        <tr class="avg"><td>Average</td><td>{{ rows.reduce((a, r) => a + Number(r.size), 0) }}</td>
          <td v-for="(c, i) in cols" :key="c.k" :style="shade(avg[i])">{{ avg[i] == null ? "–" : avg[i] + "%" }}</td></tr>
        <tr v-for="r in rows" :key="r.cohort_day">
          <td>{{ r.cohort_day }}</td><td>{{ r.size }}</td>
          <td v-for="c in cols" :key="c.k" :style="shade(cell(r, c))">{{ cell(r, c) == null ? "" : cell(r, c) + "%" }}</td>
        </tr>
      </tbody>
    </table>
    <p class="hint">Needs events on later days: a cohort fills in as each day passes. Retention counts any event as activity.</p>
  </el-card>
</template>

<style scoped>
.cohort { width: 100%; border-collapse: collapse; font-size: 13px; }
.cohort th, .cohort td { padding: 7px 10px; text-align: center; border-bottom: 1px solid #ebeef5; }
.cohort th:first-child, .cohort td:first-child { text-align: left; }
.cohort tr.avg td { font-weight: 600; }
</style>
