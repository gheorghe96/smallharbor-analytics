<script setup lang="ts">
import { ref, computed, watch, onMounted } from "vue";
import Chart from "../components/Chart.vue";
import KpiCard from "../components/KpiCard.vue";
import { useRouter } from "vue-router";
import { supabase } from "../supabase";
import { rpc, money, fmtTime, short, kindTag, sum, halves, change, downloadCsv } from "../api";
import { xAxis, yAxis, gradient, PALETTE } from "../theme";
import { env } from "../env";
import { marks, loadMarks, markLine } from "../marks";

const props = defineProps<{ id: string; days: number }>();
const router = useRouter();
const s = ref<any>(null);
const daily = ref<any[]>([]);
const dim = ref("product");
const by = ref<any[]>([]);
const recent = ref<any[]>([]);
const ltv = ref<any[]>([]);
const mcols = ["m0", "m1", "m2", "m3", "m4", "m5"];

async function load() {
  const a = { p_app: props.id, p_env: env.value };
  const [sm, d] = await Promise.all([
    rpc("analytics_revenue_summary", { ...a, p_days: props.days }),
    rpc("analytics_revenue_daily", { ...a, p_days: props.days * 2 }), // 2× for the previous-period comparison
  ]);
  s.value = sm[0]; daily.value = d; loadMarks(props.id, env.value);
  ltv.value = await rpc("analytics_revenue_cohorts", { ...a, p_months: 6 });
  await loadBy();
  recent.value = (await supabase.from("analytics_purchases").select("*").eq("app_id", props.id).eq("environment", env.value)
    .order("created_at", { ascending: false }).limit(50)).data ?? [];
}
async function loadBy() {
  by.value = await rpc("analytics_revenue_by", { p_app: props.id, p_env: env.value, p_days: props.days, p_dim: dim.value });
}
onMounted(load);
watch([() => props.days, env], load);
watch(dim, loadBy);

const parts = computed(() => halves(daily.value));
const cur = computed(() => parts.value[1]); const prev = computed(() => parts.value[0]);
const net = computed(() => (s.value ? Number(s.value.revenue_usd) - Number(s.value.refunds_usd) : 0));
const prevNet = computed(() => sum(prev.value, "revenue_usd"));
const conv = computed(() => (s.value && s.value.total_users > 0 ? Math.round((s.value.paying_users / s.value.total_users) * 1000) / 10 : 0));
const maxBy = computed(() => Math.max(...by.value.map((b) => Number(b.revenue_usd)), 1));

const chartOption = computed(() => ({
  _m: marks.value.length,
  tooltip: { trigger: "axis" }, legend: { right: 0, data: ["Revenue (USD)", "New payers", "Trials"] },
  grid: { left: 44, right: 36, top: 32, bottom: 24 },
  xAxis: xAxis(cur.value.map((d) => d.day.slice(5))),
  yAxis: [yAxis({ minInterval: undefined, axisLabel: { color: "#8a94a6", fontSize: 11, formatter: "${value}" } }), yAxis({ splitLine: { show: false } })],
  series: [
    { name: "Revenue (USD)", type: "bar", barMaxWidth: 24, markLine: markLine(cur.value.map((d) => d.day.slice(5))), itemStyle: { borderRadius: [5, 5, 0, 0], color: gradient(PALETTE[0], 1) }, data: cur.value.map((d) => Number(d.revenue_usd)) },
    { name: "New payers", type: "line", yAxisIndex: 1, symbol: "circle", symbolSize: 5, data: cur.value.map((d) => d.new_payers) },
    { name: "Trials", type: "line", yAxisIndex: 1, symbol: "none", lineStyle: { type: "dashed" }, data: cur.value.map((d) => d.trials) },
  ],
}));
</script>

<template>
  <template v-if="s">
    <div class="hero">
      <div>
        <div class="muted">Net revenue · last {{ days }} days</div>
        <div class="big">{{ money(net) }}</div>
        <div class="muted small">{{ money(s.all_time_revenue_usd) }} all time · refunds {{ money(s.refunds_usd) }}</div>
      </div>
      <div class="hero-kpis">
        <div><b>{{ s.purchases }}</b><span>new purchases</span></div>
        <div><b>{{ s.renewals }}</b><span>renewals</span></div>
        <div><b>{{ s.paying_users }}</b><span>paying users</span></div>
        <div><b>{{ conv }}%</b><span>users → paying</span></div>
      </div>
    </div>

    <div class="kpis">
      <KpiCard label="Net revenue" :value="money(net)" :delta="change(sum(cur, 'revenue_usd'), prevNet)" :spark="cur.map((d) => Number(d.revenue_usd))" :sub="`vs previous ${days} days`" />
      <KpiCard label="New payers" :value="sum(cur, 'new_payers')" :delta="change(sum(cur, 'new_payers'), sum(prev, 'new_payers'))" :spark="cur.map((d) => Number(d.new_payers))" accent="#16b394" />
      <KpiCard label="Trials started" :value="s.trials" :delta="change(sum(cur, 'trials'), sum(prev, 'trials'))" :spark="cur.map((d) => Number(d.trials))" :sub="s.trial_to_paid_pct == null ? 'no conversions yet' : `${s.trial_to_paid_pct}% convert to paid`" accent="#f5a524" />
      <KpiCard label="ARPU" :value="money(s.arpu)" sub="per user" accent="#9b6bff" />
      <KpiCard label="ARPPU" :value="money(s.arppu)" sub="per paying user" accent="#2bb3e8" />
      <KpiCard label="Refunds" :value="money(s.refunds_usd)" bad-up accent="#ef5b7b" />
    </div>
  </template>

  <el-card style="margin-bottom: 16px"><template #header>Revenue over time</template><Chart :option="chartOption" :height="300" /></el-card>

  <div class="grid2">
    <el-card>
      <template #header>
        <div class="card-head">
          <span class="grow">Revenue by</span>
          <el-select v-model="dim" size="small" style="width: 140px">
            <el-option value="product" label="Product" /><el-option value="country" label="Country" /><el-option value="platform" label="Platform" />
            <el-option value="period" label="Period" /><el-option value="currency" label="Currency" /><el-option value="version" label="App version" />
          </el-select>
        </div>
      </template>
      <div class="barlist">
        <div v-for="b in by.slice(0, 9)" :key="b.label" class="row">
          <div class="fill" :style="{ width: (Number(b.revenue_usd) / maxBy) * 100 + '%' }" />
          <span class="t">{{ b.label || "unknown" }}</span><span class="n">{{ money(b.revenue_usd) }} · {{ b.users }} payers</span>
        </div>
        <div v-if="!by.length" class="muted" style="padding: 24px 0; text-align: center">No revenue in this period</div>
      </div>
    </el-card>
    <el-card header="Recent purchase events">
      <el-table :data="recent" size="small" max-height="330" style="cursor: pointer"
        @row-click="(r: any) => r.user_id && router.push(`/apps/${id}/users/${r.user_id}`)">
        <el-table-column label="Time" width="150"><template #default="{ row }">{{ fmtTime(row.created_at) }}</template></el-table-column>
        <el-table-column label="Type" width="110"><template #default="{ row }"><el-tag :type="(kindTag[row.kind] as any)" size="small">{{ row.kind }}</el-tag></template></el-table-column>
        <el-table-column prop="product_id" label="Product" min-width="140" show-overflow-tooltip />
        <el-table-column label="≈ USD" width="80"><template #default="{ row }">{{ money(row.amount_usd) }}</template></el-table-column>
        <el-table-column label="User" width="90"><template #default="{ row }"><code v-if="row.user_id">{{ short(row.user_id) }}</code><span v-else>–</span></template></el-table-column>
      </el-table>
    </el-card>
  </div>
  <el-card style="margin-top: 16px">
    <template #header><div class="card-head"><span class="grow">Revenue per payer by first-payment month</span>
      <el-button size="small" :disabled="!ltv.length" @click="downloadCsv('revenue-cohorts', ltv)">Export CSV</el-button></div></template>
    <el-table :data="ltv" size="small" empty-text="No payers yet">
      <el-table-column label="First paid" width="110"><template #default="{ row }">{{ row.cohort_month.slice(0, 7) }}</template></el-table-column>
      <el-table-column prop="payers" label="Payers" width="90" />
      <el-table-column v-for="(m, i) in mcols" :key="m" :label="i === 0 ? 'Month 0' : `+${i} mo`" min-width="86"><template #default="{ row }">{{ money(row[m]) }}</template></el-table-column>
    </el-table>
    <p class="hint">Average cumulative revenue of one payer, net of refunds, from the month they first paid. The curve flattening shows what a payer is worth over time (LTV).</p>
  </el-card>
  <p class="hint">USD values are approximate (fixed exchange rates stored in <code>analytics_fx</code>). Purchases from the SDK and from store notifications are de-duplicated by transaction id.</p>
</template>

<style scoped>
.hero { display: flex; align-items: center; justify-content: space-between; gap: 24px; flex-wrap: wrap; padding: 22px 24px; margin-bottom: 16px; border-radius: 16px; border: 1px solid var(--sh-border);
  background: linear-gradient(135deg, var(--sh-accent-soft), transparent 70%), var(--sh-card); }
.big { font-size: 42px; font-weight: 700; letter-spacing: -.03em; line-height: 1.1; margin: 4px 0; font-variant-numeric: tabular-nums; }
.small { font-size: 12.5px; }
.hero-kpis { display: flex; gap: 28px; flex-wrap: wrap; }
.hero-kpis b { display: block; font-size: 22px; letter-spacing: -.02em; }
.hero-kpis span { font-size: 12px; color: var(--sh-muted); }
</style>
