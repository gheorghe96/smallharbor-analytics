<script setup lang="ts">
import { ref, watch, onMounted } from "vue";
import { useRouter } from "vue-router";
import { rpc, money, fmtTime, short } from "../api";
import { env } from "../env";

const props = defineProps<{ id: string; days: number }>();
const router = useRouter();
const s = ref<any>(null);
const rows = ref<any[]>([]);
const status = ref("all");

async function loadList() {
  rows.value = await rpc("analytics_subscriptions_list", {
    p_app: props.id, p_env: env.value, p_status: status.value === "all" ? null : status.value, p_limit: 200,
  });
}
async function load() {
  s.value = (await rpc("analytics_subscriptions_summary", { p_app: props.id, p_env: env.value }))[0];
  await loadList();
}
onMounted(load);
watch(env, load);
watch(status, loadList);

const tag: Record<string, string> = { active: "success", trial: "warning", expired: "info", refunded: "danger" };
const left = (iso: string | null) => {
  if (!iso) return "–";
  const d = Math.ceil((new Date(iso).getTime() - Date.now()) / 86400000);
  return d >= 0 ? `in ${d}d` : `${-d}d ago`;
};
</script>

<template>
  <div v-if="s" class="kpis">
    <div class="kpi"><div class="v">{{ s.active }}</div><div class="l">Active subscriptions</div></div>
    <div class="kpi"><div class="v">{{ s.trial }}</div><div class="l">In trial</div></div>
    <div class="kpi"><div class="v">{{ money(s.mrr_usd) }}</div><div class="l">MRR (≈ USD)</div></div>
    <div class="kpi"><div class="v">{{ s.will_cancel }}</div><div class="l">Won't renew</div></div>
    <div class="kpi"><div class="v">{{ s.new_30d }}</div><div class="l">New (30d)</div></div>
    <div class="kpi"><div class="v">{{ s.renewals_30d }}</div><div class="l">Renewals (30d)</div></div>
    <div class="kpi"><div class="v">{{ s.expired_30d }}</div><div class="l">Expired (30d)</div></div>
    <div class="kpi"><div class="v">{{ s.expired }}</div><div class="l">Expired (total)</div></div>
    <div class="kpi"><div class="v">{{ s.refunded }}</div><div class="l">Refunded</div></div>
  </div>

  <el-card>
    <template #header>
      <div style="display: flex; align-items: center; gap: 12px">
        <span style="flex: 1">Subscriptions</span>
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
