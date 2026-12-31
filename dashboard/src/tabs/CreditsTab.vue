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
const keys = ref<any[]>([]);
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
  const [a, k] = await Promise.all([
    supabase.from("analytics_apps").select("credits_enabled").eq("id", props.id).single(),
    supabase.from("analytics_server_keys").select("id,prefix,created_at,revoked_at").eq("app_id", props.id).order("created_at", { ascending: false }),
  ]);
  enabled.value = !!a.data?.credits_enabled;
  keys.value = k.data ?? [];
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
  if (v) { ElMessage.success("Credits are on. Next: give products credits, then create a server key."); await loadStats(); }
}

// ---- server keys --------------------------------------------------------------------------------
const newKey = ref("");
const keyDlg = ref(false);
async function createKey() {
  const { data, error } = await supabase.rpc("analytics_create_server_key", { p_app: props.id });
  if (error) return fail(error);
  newKey.value = data as string; keyDlg.value = true;
  await load();
}
async function revoke(k: any) {
  try {
    await ElMessageBox.confirm(`Revoke the key starting ${k.prefix}…? Any backend using it stops being able to spend credits immediately.`, "Revoke server key", { type: "warning", confirmButtonText: "Revoke" });
  } catch { return; }
  const { error } = await supabase.rpc("analytics_revoke_server_key", { p_id: k.id });
  if (error) return fail(error);
  await load();
}
async function copy(t: string) { await navigator.clipboard.writeText(t); ElMessage.success("Copied"); }
const liveKeys = computed(() => keys.value.filter((k) => !k.revoked_at).length);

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
      <el-card style="margin-bottom: 16px">
        <template #header>
          <div class="row"><b>Server keys</b><span class="muted small">Your backend uses a key to spend credits. Never put it in the app.</span><div class="spacer" />
            <el-button size="small" type="primary" @click="createKey">Create server key</el-button></div>
        </template>
        <el-table :data="keys" size="small" empty-text="No server keys yet. Create one to let your backend spend credits.">
          <el-table-column label="Key" min-width="160"><template #default="{ row }"><code>{{ row.prefix }}…</code></template></el-table-column>
          <el-table-column label="Created" width="190"><template #default="{ row }">{{ fmtTime(row.created_at) }}</template></el-table-column>
          <el-table-column label="Status" width="110"><template #default="{ row }"><el-tag :type="row.revoked_at ? 'info' : 'success'" size="small">{{ row.revoked_at ? "revoked" : "active" }}</el-tag></template></el-table-column>
          <el-table-column width="100" align="right"><template #default="{ row }"><el-button v-if="!row.revoked_at" size="small" text type="danger" @click="revoke(row)">Revoke</el-button></template></el-table-column>
        </el-table>
        <p v-if="!liveKeys" class="muted small" style="margin-bottom: 0">Without an active key nothing can spend credits. Credits can still be granted by purchases.</p>
      </el-card>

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

    <el-dialog v-model="keyDlg" title="Your server key" width="560px">
      <p style="margin-top: 0">Copy it now. It is shown once and cannot be recovered; if you lose it, create a new one and revoke this one.</p>
      <div class="keybox"><code>{{ newKey }}</code></div>
      <template #footer><el-button @click="copy(newKey)">Copy</el-button><el-button type="primary" @click="keyDlg = false; newKey = ''">Done</el-button></template>
    </el-dialog>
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
