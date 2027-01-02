<script setup lang="ts">
import { ref, computed, onMounted, watch } from "vue";
import { ElMessage, ElMessageBox } from "element-plus";
import { supabase, SUPABASE_URL } from "../supabase";
import KpiCard from "../components/KpiCard.vue";
import Chart from "../components/Chart.vue";
import { fmtTime, compact } from "../api";

const props = defineProps<{ id: string; days: number }>();
const emit = defineEmits<{ (e: "goto", tab: string): void }>();

const loading = ref(true);
const enabled = ref(false);
const stats = ref<any>(null);
const ins = ref<any>(null);
const fail = (e: any) => { ElMessage.error(e?.message ?? "Something went wrong"); return false; };

async function loadStats() {
  const { data, error } = await supabase.rpc("analytics_credit_stats", { p_app: props.id, p_days: props.days });
  if (error) console.error(error.message);
  stats.value = data ?? null;
  const r = await supabase.rpc("analytics_credit_insights", { p_app: props.id, p_days: props.days });
  if (r.error) console.error(r.error.message);
  ins.value = r.data ?? null;
}
async function load() {
  const a = await supabase.from("analytics_apps").select("credits_enabled").eq("id", props.id).single();
  enabled.value = !!a.data?.credits_enabled;
  if (enabled.value) await loadStats();
  loading.value = false;
}
onMounted(load);
watch(() => props.days, () => enabled.value && loadStats());

async function setEnabled(v: boolean) {
  if (!v) {
    try {
      await ElMessageBox.confirm("Turn credits off? Spending and new credit grants stop immediately. Existing balances are kept and come back if you turn it on again.", "Turn off credits", { type: "warning", confirmButtonText: "Turn off" });
    } catch { return; }
  }
  const { error } = await supabase.from("analytics_apps").update({ credits_enabled: v }).eq("id", props.id);
  if (error) return fail(error);
  enabled.value = v;
  if (v) { ElMessage.success("Credits are on. Next: give your products credits."); await loadStats(); }
}

// ---- usage --------------------------------------------------------------------------------------
const daily = computed(() => stats.value?.daily ?? []);
const sumOf = (k: string) => daily.value.reduce((a: number, r: any) => a + Number(r[k] ?? 0), 0);
const chartOption = computed(() => ({
  tooltip: { trigger: "axis" },
  legend: { data: ["Granted", "Spent", "Written off"] },
  xAxis: { type: "category", data: daily.value.map((r: any) => r.day) },
  yAxis: { type: "value" },
  series: [
    { name: "Granted", type: "bar", data: daily.value.map((r: any) => r.granted), itemStyle: { color: "#16b394" } },
    { name: "Spent", type: "bar", data: daily.value.map((r: any) => r.spent), itemStyle: { color: "#5b6cff" } },
    { name: "Written off", type: "bar", data: daily.value.map((r: any) => r.lost), itemStyle: { color: "#ef5b7b" } },
  ],
}));
const who = (o: string) => (o.startsWith("a:") ? o.slice(2) : o.slice(2, 10) + "…");

// ---- API example --------------------------------------------------------------------------------
const base = `${SUPABASE_URL}/functions/v1/sdk`;
const example = computed(() => `# Your backend, before it does expensive work for a user. The key is secret: keep it on the server.
KEY="shs_..."                       # created above, shown once

# 1. Can they afford it? (no charge)
curl -s ${base}/credits-check -H "Authorization: Bearer $KEY" \\
  -d '{ "accountId": "user-42", "cost": 15 }'
# -> { "ok": true, "balance": { "subscription": 80, "extra": 0, "bonus": 0, "total": 80 }, "shortBy": 0 }

# 2. Charge it. requestId makes retries safe: the same id is only ever charged once.
curl -s ${base}/credits-spend -H "Authorization: Bearer $KEY" \\
  -d '{ "accountId": "user-42", "cost": 15, "requestId": "gen_9f2c", "reason": "video" }'
# 200 { "ok": true, "spent": 15, "balance": {...} }   or   402 { "error": "insufficient_credits", "shortBy": 7 }

# 3. The generation failed: give the credits back (once).
curl -s ${base}/credits-refund -H "Authorization: Bearer $KEY" \\
  -d '{ "accountId": "user-42", "requestId": "gen_9f2c" }'`);
</script>

<template>
  <div v-loading="loading">
    <el-card style="margin-bottom: 16px">
      <div class="row">
        <div style="flex: 1; min-width: 260px">
          <b>Credits (wallet)</b>
          <p class="muted small" style="margin: 4px 0 0">
            Optional. Subscriptions can give credits every paid period, one-time packs add extra credits, and your backend spends them per request.
            Apps that only sell subscriptions never need this.
          </p>
        </div>
        <el-switch :model-value="enabled" size="large" active-text="On" inactive-text="Off" @change="(v: any) => setEnabled(!!v)" />
      </div>
    </el-card>

    <template v-if="enabled">

      <template v-if="stats">
        <div class="kpis">
          <KpiCard label="Granted" :value="compact(sumOf('granted'))" sub="credits added in range" accent="#16b394" />
          <KpiCard label="Spent" :value="compact(sumOf('spent'))" sub="net of refunds" accent="#5b6cff" />
          <KpiCard label="Written off" :value="compact(sumOf('lost'))" sub="expired or refunded away" accent="#ef5b7b" />
          <KpiCard label="Outstanding now" :value="compact(Number(stats.outstanding))" sub="usable credits held by users" accent="#f5a524" />
          <KpiCard label="Wallets" :value="stats.wallets" :sub="`${stats.empty} empty`" />
        </div>
        <div v-if="ins" class="kpis">
          <KpiCard label="Median balance" :value="Math.round(Number(ins.median_balance))" :sub="`average ${ins.avg_balance} · top 10% hold ${Math.round(Number(ins.p90_balance))}+`" />
          <KpiCard label="Running low" :value="ins.low_balance_users" accent="#f5a524" sub="wallets with 1–10 credits left" />
          <KpiCard label="Ran out" :value="ins.denied_owners" accent="#ef5b7b" bad-up :sub="`${ins.denials} refused spends in ${days} days`" />
          <KpiCard label="Bought more after" :value="ins.recovered_owners" accent="#16b394" :sub="ins.denied_owners ? `${Math.round((Number(ins.recovered_owners) / Number(ins.denied_owners)) * 100)}% of those who ran out got credits within 7 days` : 'nobody ran out yet'" />
        </div>
        <el-card style="margin-bottom: 16px"><template #header>Credits per day</template><Chart :option="chartOption" :height="280" /></el-card>
        <div class="grid2">
          <el-card header="Spend by reason">
            <el-table :data="stats.reasons" size="small" empty-text="No spending in this range. Pass a reason when you spend (for example “image” or “video”).">
              <el-table-column prop="reason" label="Reason" min-width="140" />
              <el-table-column prop="requests" label="Requests" width="100" />
              <el-table-column prop="spent" label="Credits" width="100" />
            </el-table>
          </el-card>
          <el-card header="Top spenders">
            <el-table :data="stats.top" size="small" empty-text="Nobody has spent credits in this range.">
              <el-table-column label="Wallet" min-width="160"><template #default="{ row }"><code>{{ who(row.owner) }}</code></template></el-table-column>
              <el-table-column prop="spent" label="Credits" width="100" />
            </el-table>
          </el-card>
        </div>
      </template>

      <el-card header="Spend from your backend">
        <pre class="snip">{{ example }}</pre>
        <p class="muted small" style="margin-bottom: 0">
          <code>accountId</code> is the id your app passes to <code>logIn</code>; use <code>userId</code> (the app user id) for users without accounts.
          Give products their credits under <a @click="emit('goto', 'products')">Products &amp; offerings</a>; look at one customer's balance and history under <a @click="emit('goto', 'customers')">Customers</a>.
        </p>
      </el-card>
    </template>

  </div>
</template>

<style scoped>
.row { display: flex; align-items: center; gap: 10px; flex-wrap: wrap; }
.spacer { flex: 1; }
.small { font-size: 12.5px; }
.muted { color: var(--sh-muted); }
.snip { margin: 0 0 12px; padding: 12px 14px; border-radius: 10px; background: var(--sh-hover); font-size: 12px; overflow-x: auto; line-height: 1.55; }
.keybox { padding: 12px 14px; border-radius: 10px; background: var(--sh-hover); word-break: break-all; }
a { color: var(--sh-accent); cursor: pointer; }
</style>
