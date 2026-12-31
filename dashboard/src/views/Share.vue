<script setup lang="ts">
import { ref, computed, onMounted } from "vue";
import { supabase } from "../supabase";
import Chart from "../components/Chart.vue";
import KpiCard from "../components/KpiCard.vue";
import { money, compact } from "../api";
import { xAxis, yAxis, gradient, PALETTE } from "../theme";

const props = defineProps<{ token: string }>();
const d = ref<any>(null);
const state = ref<"loading" | "ok" | "gone">("loading");

onMounted(async () => {
  const { data } = await supabase.rpc("analytics_shared_overview", { p_token: props.token });
  if (data) { d.value = data; state.value = "ok"; } else state.value = "gone";
});
const daily = computed(() => d.value?.daily ?? []);
const option = computed(() => ({
  tooltip: { trigger: "axis" }, legend: { right: 0, data: ["Active users", "New users"] },
  grid: { left: 36, right: 8, top: 32, bottom: 24 },
  xAxis: xAxis(daily.value.map((r: any) => r.day.slice(5))), yAxis: yAxis(),
  series: [
    { name: "Active users", type: "line", smooth: true, symbol: "none", lineStyle: { width: 2.5 }, areaStyle: { color: gradient(PALETTE[0]) }, data: daily.value.map((r: any) => r.active_users) },
    { name: "New users", type: "bar", barMaxWidth: 18, itemStyle: { color: PALETTE[1], opacity: .8 }, data: daily.value.map((r: any) => r.new_users) },
  ],
}));
</script>

<template>
  <div class="share">
    <div v-if="state === 'loading'" class="muted" style="text-align: center; padding: 80px 0">Loading…</div>
    <el-empty v-else-if="state === 'gone'" description="This link is not valid any more. Ask whoever sent it for a new one." />
    <template v-else>
      <div class="head"><h2>{{ d.app }}</h2><span class="muted">{{ d.title }} · read-only · updated {{ new Date(d.generated_at).toLocaleString() }}</span></div>
      <div class="kpis">
        <KpiCard label="Users" :value="compact(Number(d.users))" :sub="`${d.new_30d} new in 30 days`" />
        <KpiCard label="Daily active" :value="d.dau" />
        <KpiCard label="Weekly active" :value="d.wau" accent="#16b394" />
        <KpiCard label="Monthly active" :value="d.mau" accent="#f5a524" />
        <KpiCard label="Revenue, 30 days" :value="money(d.revenue_30d)" accent="#9b6bff" />
        <KpiCard label="MRR" :value="money(d.mrr)" :sub="`${d.active_subscribers} active subscribers`" accent="#2bb3e8" />
      </div>
      <el-card><template #header>Users, last 30 days</template><Chart :option="option" :height="300" /></el-card>
      <p class="hint" style="text-align: center">Shared with Smallharbor Analytics. This page shows totals only.</p>
    </template>
  </div>
</template>

<style scoped>
.share { max-width: 1000px; margin: 0 auto; padding-top: 12px; }
.head { margin-bottom: 18px; }
.head h2 { margin: 0 0 4px; }
</style>
