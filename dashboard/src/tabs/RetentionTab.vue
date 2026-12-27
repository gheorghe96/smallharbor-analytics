<script setup lang="ts">
import { ref, computed, watch, onMounted } from "vue";
import Chart from "../components/Chart.vue";
import { rpc, pct } from "../api";
import { xAxis, gradient, PALETTE } from "../theme";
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
const total = computed(() => rows.value.reduce((a, r) => a + Number(r.size), 0));
const shade = (v: number | null) => (v == null ? "" : `background: rgba(91,108,255,${Math.min(0.12 + (v / 100) * 1.05, 0.95)}); color: ${v >= 55 ? "#fff" : "var(--sh-text)"}`);
const chartOption = computed(() => ({
  tooltip: { trigger: "axis", valueFormatter: (v: any) => (v == null ? "–" : v + "%") },
  grid: { left: 40, right: 20, top: 24, bottom: 24 },
  xAxis: { ...xAxis(cols.map((c) => c.l)), boundaryGap: false },
  yAxis: { type: "value", max: 100, axisLabel: { formatter: "{value}%", color: "#8a94a6", fontSize: 11 }, splitLine: { lineStyle: { type: "dashed", color: "#8a94a633" } } },
  series: [{ type: "line", smooth: true, symbolSize: 8, lineStyle: { width: 3 }, data: avg.value, label: { show: true, formatter: "{c}%", position: "top" }, areaStyle: { color: gradient(PALETTE[0]) } }],
}));
</script>

<template>
  <div class="grid2" style="grid-template-columns: 1.2fr 1fr">
    <el-card>
      <template #header>Retention curve</template>
      <Chart :option="chartOption" :height="240" />
      <p class="hint" style="margin-top: 4px">Share of new users who came back on exactly day N, averaged over all cohorts old enough to measure.</p>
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

  <el-card header="Cohorts by first-seen day">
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
    <p class="hint">A cohort fills in as each day passes. Retention counts any event as activity.</p>
  </el-card>
</template>

<style scoped>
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
