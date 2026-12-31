<script setup lang="ts">
import { ref, computed, watch, onMounted } from "vue";
import { useRouter } from "vue-router";
import KpiCard from "../components/KpiCard.vue";
import Chart from "../components/Chart.vue";
import { rpc, money, fmtTime, short, downloadCsv, pct } from "../api";
import { xAxis, yAxis, PALETTE } from "../theme";
import { env } from "../env";

const props = defineProps<{ id: string; days: number }>();
const router = useRouter();
const s = ref<any>(null);
const rows = ref<any[]>([]);
const status = ref("all");
const trend = ref<any[]>([]);
const cohorts = ref<any[]>([]);
const cohortPeriod = ref("month");
const products = ref<any[]>([]);
async function loadExtra() {
  const a = { p_app: props.id, p_env: env.value };
  [trend.value, products.value] = await Promise.all([
    rpc("analytics_subscription_trend", { ...a, p_days: props.days }),
    rpc("analytics_product_performance", { ...a, p_days: props.days }),
  ]);
  await loadCohorts();
}
async function loadCohorts() { cohorts.value = await rpc("analytics_renewal_cohorts", { p_app: props.id, p_env: env.value, p_period: cohortPeriod.value, p_months: 6 }); }
const rc = [1, 2, 3, 4, 5, 6];
const shade = (v: number | null) => (v == null ? "" : `background: rgba(91,108,255,${Math.min(0.12 + (v / 100) * 1.05, 0.95)}); color: ${v >= 55 ? "#fff" : "var(--sh-text)"}`);
const cohortCell = (r: any, k: number) => (r.size > 0 ? pct(r["r" + k], r.size) : null);
const trendOption = computed(() => ({
  tooltip: { trigger: "axis" }, legend: { right: 0, data: ["MRR", "New MRR", "Churned MRR"] },
  grid: { left: 44, right: 12, top: 32, bottom: 24 },
  xAxis: xAxis(trend.value.map((d) => d.day.slice(5))),
  yAxis: yAxis({ minInterval: undefined, axisLabel: { color: "#8a94a6", fontSize: 11, formatter: "${value}" } }),
  series: [
    { name: "MRR", type: "line", smooth: true, symbol: "none", lineStyle: { width: 2.5 }, areaStyle: { opacity: .1 }, data: trend.value.map((d) => Number(d.mrr_usd)) },
    { name: "New MRR", type: "bar", stack: "m", barMaxWidth: 18, itemStyle: { color: PALETTE[1] }, data: trend.value.map((d) => Number(d.new_mrr)) },
    { name: "Churned MRR", type: "bar", stack: "m", barMaxWidth: 18, itemStyle: { color: PALETTE[3] }, data: trend.value.map((d) => -Number(d.churned_mrr)) },
  ],
}));
const subsOption = computed(() => ({
  tooltip: { trigger: "axis" }, grid: { left: 36, right: 12, top: 16, bottom: 24 },
  xAxis: xAxis(trend.value.map((d) => d.day.slice(5))), yAxis: yAxis(),
  series: [{ name: "Active subscriptions", type: "line", step: "end", symbol: "none", lineStyle: { width: 2.5 }, areaStyle: { opacity: .1 }, data: trend.value.map((d) => Number(d.active_subs)) }],
}));
const netNew = computed(() => trend.value.reduce((a, d) => a + Number(d.new_subs) - Number(d.churned_subs), 0));
const churnRate = computed(() => {
  const start = Number(trend.value[0]?.active_subs ?? 0), lost = trend.value.reduce((a, d) => a + Number(d.churned_subs), 0);
  return start ? Math.round((lost / start) * 1000) / 10 : null;
});

async function loadList() {
  rows.value = await rpc("analytics_subscriptions_list", {
    p_app: props.id, p_env: env.value, p_status: status.value === "all" ? null : status.value, p_limit: 200,
  });
}
async function load() {
  s.value = (await rpc("analytics_subscriptions_summary", { p_app: props.id, p_env: env.value }))[0];
  await Promise.all([loadList(), loadExtra()]);
}
onMounted(load);
watch([env, () => props.days], load);
watch(cohortPeriod, loadCohorts);
watch(status, loadList);

const tag: Record<string, string> = { active: "success", trial: "warning", expired: "info", refunded: "danger" };
const left = (iso: string | null) => {
  if (!iso) return "–";
  const d = Math.ceil((new Date(iso).getTime() - Date.now()) / 86400000);
  return d >= 0 ? `in ${d}d` : `${-d}d ago`;
};
</script>

<template>
  <template v-if="s">
    <div class="kpis">
      <KpiCard label="MRR (≈ USD)" :value="money(s.mrr_usd)" sub="monthly recurring revenue" />
      <KpiCard label="Active subscriptions" :value="s.active" :sub="`${s.new_30d} new · ${s.renewals_30d} renewals (30d)`" accent="#16b394" />
      <KpiCard label="In trial" :value="s.trial" accent="#f5a524" />
      <KpiCard label="Won't renew" :value="s.will_cancel" sub="auto-renew turned off" accent="#ef5b7b" />
      <KpiCard label="Expired (30d)" :value="s.expired_30d" :sub="`${s.expired} expired in total`" accent="#8a94a6" />
      <KpiCard label="Refunded" :value="s.refunded" bad-up accent="#ef5b7b" />
    </div>
    <div class="dist">
      <div v-for="seg in [['Active', s.active, '#16b394'], ['Trial', s.trial, '#f5a524'], ['Expired', s.expired, '#8a94a6'], ['Refunded', s.refunded, '#ef5b7b']]" :key="seg[0] as string"
        :style="{ flex: Math.max(Number(seg[1]), 0.0001), background: seg[2] as string }" :title="`${seg[0]}: ${seg[1]}`" />
    </div>
    <div class="legend"><span v-for="seg in [['Active', s.active, '#16b394'], ['Trial', s.trial, '#f5a524'], ['Expired', s.expired, '#8a94a6'], ['Refunded', s.refunded, '#ef5b7b']]" :key="seg[0] as string"><i :style="{ background: seg[2] as string }" />{{ seg[0] }} {{ seg[1] }}</span></div>
  </template>

  <div class="grid2">
    <el-card>
      <template #header><div class="card-head"><span class="grow">MRR movement</span>
        <span class="muted" style="font-size: 12px">net {{ netNew >= 0 ? "+" : "" }}{{ netNew }} subs · churn {{ churnRate == null ? "–" : churnRate + "%" }} in {{ days }} days</span></div></template>
      <Chart :option="trendOption" :height="260" />
      <p class="hint">Estimated from each subscription's start and end dates. A plan change or a reactivation shows as the subscription's latest state.</p>
    </el-card>
    <el-card>
      <template #header><div class="card-head"><span class="grow">Active subscriptions over time</span></div></template>
      <Chart :option="subsOption" :height="260" />
    </el-card>
  </div>

  <div class="grid2">
    <el-card>
      <template #header>
        <div class="card-head"><span class="grow">Renewal cohorts</span>
          <el-radio-group v-model="cohortPeriod" size="small"><el-radio-button value="week">Weekly</el-radio-button><el-radio-button value="month">Monthly</el-radio-button><el-radio-button value="year">Yearly</el-radio-button></el-radio-group></div>
      </template>
      <table v-if="cohorts.length" class="cohort">
        <thead><tr><th>Started</th><th>Subs</th><th v-for="k in rc" :key="k">Renewal {{ k }}</th></tr></thead>
        <tbody><tr v-for="r in cohorts" :key="r.cohort_month"><td>{{ r.cohort_month.slice(0, 7) }}</td><td>{{ r.size }}</td>
          <td v-for="k in rc" :key="k"><span class="cellv" :style="shade(cohortCell(r, k))">{{ cohortCell(r, k) }}%</span></td></tr></tbody>
      </table>
      <el-empty v-else description="No subscriptions of this length yet" :image-size="56" />
      <p class="hint">Of the subscriptions that started in a month, the share that renewed at least k times. Renewals not yet due are counted as not renewed, so recent cohorts read low.</p>
    </el-card>
    <el-card>
      <template #header><div class="card-head"><span class="grow">Product performance</span><span class="muted" style="font-size: 12px">last {{ days }} days</span>
        <el-button size="small" :disabled="!products.length" @click="downloadCsv('products', products)">Export CSV</el-button></div></template>
      <el-table :data="products" size="small" empty-text="No sales in this period">
        <el-table-column prop="product_id" label="Product" min-width="150" show-overflow-tooltip />
        <el-table-column label="Sales" width="70"><template #default="{ row }">{{ Number(row.purchases) + Number(row.renewals) }}</template></el-table-column>
        <el-table-column label="Revenue" width="90"><template #default="{ row }">{{ money(row.revenue_usd) }}</template></el-table-column>
        <el-table-column label="Refunds" width="90"><template #default="{ row }">{{ row.refunds }}<span v-if="row.refund_rate_pct != null" class="muted"> · {{ row.refund_rate_pct }}%</span></template></el-table-column>
        <el-table-column label="Trial → paid" width="110"><template #default="{ row }">{{ row.trials > 0 ? `${row.trials_converted}/${row.trials} · ${row.trial_to_paid_pct}%` : "–" }}</template></el-table-column>
      </el-table>
    </el-card>
  </div>

  <el-card>
    <template #header>
      <div style="display: flex; align-items: center; gap: 12px">
        <span style="flex: 1">Subscriptions</span>
        <el-button size="small" :disabled="!rows.length" @click="downloadCsv('subscriptions', rows)">Export CSV</el-button>
        <el-radio-group v-model="status" size="small">
          <el-radio-button value="all">All</el-radio-button>
          <el-radio-button value="active">Active</el-radio-button>
          <el-radio-button value="trial">Trial</el-radio-button>
          <el-radio-button value="expired">Expired</el-radio-button>
          <el-radio-button value="refunded">Refunded</el-radio-button>
        </el-radio-group>
      </div>
    </template>
    <el-table :data="rows" size="small" max-height="560"
      @row-click="(r: any) => r.user_id && router.push(`/apps/${id}/users/${r.user_id}`)" style="cursor: pointer">
      <el-table-column label="Status" width="100"><template #default="{ row }"><el-tag :type="(tag[row.status] as any)" size="small">{{ row.status }}</el-tag></template></el-table-column>
      <el-table-column prop="product_id" label="Product" />
      <el-table-column prop="period" label="Period" width="90" />
      <el-table-column label="Started" width="170"><template #default="{ row }">{{ fmtTime(row.started_at) }}</template></el-table-column>
      <el-table-column label="Ends / ended" width="150"><template #default="{ row }">{{ row.period === "lifetime" ? "never" : left(row.expires_at) }}</template></el-table-column>
      <el-table-column label="Renews" width="90"><template #default="{ row }">{{ row.period === "lifetime" ? "–" : row.auto_renew === false ? "off" : row.auto_renew ? "on" : "?" }}</template></el-table-column>
      <el-table-column prop="renewal_count" label="Renewals" width="90" />
      <el-table-column label="Price ≈ USD" width="110"><template #default="{ row }">{{ money(row.amount_usd) }}</template></el-table-column>
      <el-table-column label="User" width="100"><template #default="{ row }"><code v-if="row.user_id">{{ short(row.user_id) }}</code><span v-else>–</span></template></el-table-column>
    </el-table>
    <p class="hint">
      Status comes from the purchase events the app SDK sends (with each subscription's end date). A daily job (03:15 UTC)
      marks a subscription <b>expired</b> once its end date is more than 3 days in the past; a later renewal brings it back
      to active. Subscriptions are refreshed whenever the app is opened, so a user who renewed but hasn't opened the app
      yet can briefly look expired.
    </p>
  </el-card>
</template>

<style scoped>
.cohort { width: 100%; border-collapse: separate; border-spacing: 3px; font-size: 13px; }
.cohort th { font-size: 11px; text-transform: uppercase; letter-spacing: .04em; color: var(--sh-muted); font-weight: 600; padding: 5px 6px; }
.cohort td { padding: 0; text-align: center; font-variant-numeric: tabular-nums; }
.cohort td:first-child, .cohort td:nth-child(2) { padding: 6px 8px; }
.cellv { display: block; padding: 6px 4px; border-radius: 7px; font-weight: 500; }
.dist { display: flex; height: 10px; border-radius: 99px; overflow: hidden; gap: 2px; margin: 4px 0 8px; }
.legend { display: flex; gap: 18px; font-size: 12.5px; color: var(--sh-muted); margin-bottom: 18px; flex-wrap: wrap; }
.legend i { display: inline-block; width: 8px; height: 8px; border-radius: 50%; margin-right: 6px; }
</style>
