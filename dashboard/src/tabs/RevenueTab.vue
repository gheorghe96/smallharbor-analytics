<script setup lang="ts">
import { ref, computed, watch, onMounted } from "vue";
import Chart from "../components/Chart.vue";
import { useRouter } from "vue-router";
import { supabase } from "../supabase";
import { rpc, money, fmtTime, short, kindTag } from "../api";
import { env } from "../env";

const props = defineProps<{ id: string; days: number }>();
const router = useRouter();
const s = ref<any>(null);
const daily = ref<any[]>([]);
const dim = ref("product");
const by = ref<any[]>([]);
const recent = ref<any[]>([]);

async function load() {
  const a = { p_app: props.id, p_env: env.value, p_days: props.days };
  s.value = (await rpc("analytics_revenue_summary", a))[0];
  daily.value = await rpc("analytics_revenue_daily", a);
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

const net = computed(() => s.value ? Number(s.value.revenue_usd) - Number(s.value.refunds_usd) : 0);
const conv = computed(() => s.value && s.value.total_users > 0 ? Math.round((s.value.paying_users / s.value.total_users) * 1000) / 10 : 0);
const chartOption = computed(() => ({
  tooltip: { trigger: "axis" }, legend: { data: ["Revenue (USD)", "New payers", "Trials"] },
  grid: { left: 50, right: 40, top: 36, bottom: 24 },
  xAxis: { type: "category", data: daily.value.map((d) => d.day.slice(5)) },
  yAxis: [{ type: "value" }, { type: "value", minInterval: 1, splitLine: { show: false } }],
  series: [
    { name: "Revenue (USD)", type: "bar", data: daily.value.map((d) => Number(d.revenue_usd)) },
    { name: "New payers", type: "line", yAxisIndex: 1, smooth: true, data: daily.value.map((d) => d.new_payers) },
    { name: "Trials", type: "line", yAxisIndex: 1, smooth: true, data: daily.value.map((d) => d.trials) },
  ],
}));
</script>

<template>
  <div v-if="s" class="kpis">
    <div class="kpi"><div class="v">{{ money(net) }}</div><div class="l">Net revenue ({{ days }}d)</div></div>
    <div class="kpi"><div class="v">{{ money(s.all_time_revenue_usd) }}</div><div class="l">All-time net</div></div>
    <div class="kpi"><div class="v">{{ s.purchases }}</div><div class="l">New purchases</div></div>
    <div class="kpi"><div class="v">{{ s.renewals }}</div><div class="l">Renewals</div></div>
    <div class="kpi"><div class="v">{{ s.paying_users }}</div><div class="l">Paying users</div></div>
    <div class="kpi"><div class="v">{{ conv }}%</div><div class="l">Users → paying</div></div>
    <div class="kpi"><div class="v">{{ money(s.arpu) }}</div><div class="l">ARPU</div></div>
    <div class="kpi"><div class="v">{{ money(s.arppu) }}</div><div class="l">ARPPU</div></div>
    <div class="kpi"><div class="v">{{ s.trials }}</div><div class="l">Trials started</div></div>
    <div class="kpi"><div class="v">{{ s.trial_to_paid_pct == null ? "–" : s.trial_to_paid_pct + "%" }}</div><div class="l">Trial → paid</div></div>
    <div class="kpi"><div class="v">{{ money(s.refunds_usd) }}</div><div class="l">Refunds</div></div>
  </div>
  <el-card style="margin-bottom: 16px"><Chart :option="chartOption" /></el-card>

  <el-card style="margin-bottom: 16px">
    <template #header>
      <div style="display: flex; align-items: center; gap: 12px">
        <span style="flex: 1">Revenue by</span>
        <el-radio-group v-model="dim" size="small">
          <el-radio-button value="product">Product</el-radio-button>
          <el-radio-button value="country">Country</el-radio-button>
          <el-radio-button value="platform">Platform</el-radio-button>
          <el-radio-button value="period">Period</el-radio-button>
          <el-radio-button value="currency">Currency</el-radio-button>
          <el-radio-button value="version">App version</el-radio-button>
        </el-radio-group>
      </div>
    </template>
    <el-table :data="by" size="small" max-height="320">
      <el-table-column prop="label" label="Value" />
      <el-table-column label="Net revenue" width="130"><template #default="{ row }">{{ money(row.revenue_usd) }}</template></el-table-column>
      <el-table-column prop="purchases" label="Transactions" width="120" />
      <el-table-column prop="users" label="Payers" width="90" />
    </el-table>
  </el-card>

  <el-card header="Recent purchase events">
    <el-table :data="recent" size="small" max-height="420"
      @row-click="(r: any) => r.user_id && router.push(`/apps/${id}/users/${r.user_id}`)" style="cursor: pointer">
      <el-table-column label="Time" width="170"><template #default="{ row }">{{ fmtTime(row.created_at) }}</template></el-table-column>
      <el-table-column label="Type" width="120"><template #default="{ row }"><el-tag :type="(kindTag[row.kind] as any)" size="small">{{ row.kind }}</el-tag></template></el-table-column>
      <el-table-column prop="product_id" label="Product" />
      <el-table-column label="Amount" width="130"><template #default="{ row }">{{ Number(row.amount).toLocaleString() }} {{ row.currency }}</template></el-table-column>
      <el-table-column label="≈ USD" width="90"><template #default="{ row }">{{ money(row.amount_usd) }}</template></el-table-column>
      <el-table-column label="User" width="100"><template #default="{ row }"><code v-if="row.user_id">{{ short(row.user_id) }}</code><span v-else>–</span></template></el-table-column>
      <el-table-column prop="source" label="Source" width="110" />
    </el-table>
    <p class="hint">USD values are approximate (fixed exchange rates stored in <code>analytics_fx</code>). Purchases from the SDK and from the RevenueCat webhook are de-duplicated by transaction id.</p>
  </el-card>
</template>
