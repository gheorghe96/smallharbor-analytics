<script setup lang="ts">
import { ref, watch, onMounted } from "vue";
import { useRouter } from "vue-router";
import KpiCard from "../components/KpiCard.vue";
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

<style scoped>
.dist { display: flex; height: 10px; border-radius: 99px; overflow: hidden; gap: 2px; margin: 4px 0 8px; }
.legend { display: flex; gap: 18px; font-size: 12.5px; color: var(--sh-muted); margin-bottom: 18px; flex-wrap: wrap; }
.legend i { display: inline-block; width: 8px; height: 8px; border-radius: 50%; margin-right: 6px; }
</style>
