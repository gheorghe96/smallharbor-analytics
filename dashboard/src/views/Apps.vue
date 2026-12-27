<script setup lang="ts">
import { ref, computed, onMounted } from "vue";
import { useRouter } from "vue-router";
import { ElMessage } from "element-plus";
import { supabase } from "../supabase";
import { rpc, money, rel, short, kindTag, compact } from "../api";
import { deleteApp } from "../deleteApp";
import StatCard from "../components/StatCard.vue";
import SetupGuide from "../components/SetupGuide.vue";
import { env } from "../env";

const router = useRouter();
const apps = ref<any[]>([]);
const stats = ref<Record<string, any>>({});
const sparks = ref<Record<string, number[]>>({});
const revenue = ref<Record<string, number>>({});
const per = ref<Record<string, any>>({});          // raw per-app data feeding the portfolio cards
const txns = ref<any[]>([]);
const stores = ref<Record<string, string>>({});
const dialog = ref(false); const name = ref(""); const created = ref<any>(null);

async function load() {
  const { data } = await supabase.from("analytics_apps").select("*").order("created_at");
  apps.value = data ?? [];
  await Promise.all(apps.value.map(async (a) => {
    const arg = { p_app: a.id, p_env: env.value };
    const [s, d, r, sub, rd] = await Promise.all([
      rpc("analytics_app_summary", arg),
      rpc("analytics_daily_stats", { ...arg, p_days: 30 }),
      rpc("analytics_revenue_summary", { ...arg, p_days: 30 }),
      rpc("analytics_subscriptions_summary", arg),
      rpc("analytics_revenue_daily", { ...arg, p_days: 30 }),
    ]);
    stats.value[a.id] = s[0];
    sparks.value[a.id] = d.slice(-14).map((x) => Number(x.active_users));
    revenue.value[a.id] = r[0] ? Number(r[0].revenue_usd) - Number(r[0].refunds_usd) : 0;
    per.value[a.id] = { sub: sub[0], daily: d, rev: rd, revNet: revenue.value[a.id], mau: Number(s[0]?.mau ?? 0) };
  }));
  await loadTxns();
}
async function loadTxns() {
  const { data } = await supabase.from("analytics_purchases").select("*").eq("environment", env.value)
    .order("created_at", { ascending: false }).limit(15);
  txns.value = data ?? [];
  const ids = [...new Set(txns.value.map((t) => t.user_id).filter(Boolean))];
  stores.value = {};
  if (ids.length) {
    const { data: u } = await supabase.from("analytics_users").select("user_id, platform").in("user_id", ids);
    for (const x of u ?? []) stores.value[x.user_id] = x.platform === "ios" || x.platform === "macos" ? "App Store" : x.platform === "android" ? "Google Play" : x.platform;
  }
}
async function create() {
  if (!name.value.trim()) return;
  const { data, error } = await supabase.from("analytics_apps").insert({ name: name.value.trim() }).select().single();
  if (error) return ElMessage.error(error.message);
  created.value = data; name.value = ""; await load();
}
async function removeApp(a: any) {
  if (await deleteApp(a, Number(stats.value[a.id]?.total_users ?? 0))) await load();
}
function close() { dialog.value = false; created.value = null; }
const num = (v: unknown) => Number(v ?? 0);
const daySum = (key: string, rowsKey: "daily" | "rev") => {
  const len = Math.max(0, ...Object.values(per.value).map((p: any) => p[rowsKey].length));
  return Array.from({ length: len }, (_, i) => Object.values(per.value).reduce((a: number, p: any) => a + num(p[rowsKey][i]?.[key]), 0));
};
const rowsOf = (f: (p: any) => number, fmt: (n: number) => string) =>
  apps.value.filter((a) => per.value[a.id]).map((a) => ({ name: a.name, hue: hue(a.name), num: f(per.value[a.id]), value: fmt(f(per.value[a.id])) }))
    .sort((x, y) => y.num - x.num);
const total = (rows: { num: number }[]) => rows.reduce((a, r) => a + r.num, 0);
const cards = computed(() => {
  const trials = rowsOf((p) => num(p.sub?.trial), String);
  const subs = rowsOf((p) => num(p.sub?.active), String);
  const mrr = rowsOf((p) => num(p.sub?.mrr_usd), (n) => money(n, 0));
  const rev = rowsOf((p) => p.revNet, (n) => money(n, 2));
  const fresh = rowsOf((p) => p.daily.reduce((a: number, d: any) => a + num(d.new_users), 0), String);
  const active = rowsOf((p) => p.mau, String);
  return [
    { title: "Active Trials", icon: "M6 2h12M6 22h12M7 2v4l5 6-5 6v4M17 2v4l-5 6 5 6v4", color: "#f5a524", total: String(total(trials)), rows: trials },
    { title: "Active Subscriptions", icon: "M4 5h16v14H4zM4 10h16M9 3v4M15 3v4", color: "#16b394", total: String(total(subs)), rows: subs },
    { title: "MRR", icon: "M21 12a9 9 0 1 1-3-6.7M21 3v6h-6", color: "#16b394", total: money(total(mrr), 0), rows: mrr },
    { title: "Revenue · 30 days", icon: "M12 2v20M17 6H9.5a3.5 3.5 0 0 0 0 7h5a3.5 3.5 0 0 1 0 7H6", color: "#16b394", total: money(total(rev), 2), rows: rev, series: daySum("revenue_usd", "rev") },
    { title: "New Customers · 30 days", icon: "M16 11a4 4 0 1 0-8 0 4 4 0 0 0 8 0zM4 21c0-4 4-6 8-6s8 2 8 6", color: "#5b6cff", total: compact(total(fresh)), rows: fresh, series: daySum("new_users", "daily") },
    { title: "Active Customers · 30 days", icon: "M16 11a4 4 0 1 0-8 0 4 4 0 0 0 8 0zM4 21c0-4 4-6 8-6s8 2 8 6", color: "#5b6cff", total: compact(total(active)), rows: active, series: daySum("active_users", "daily") },
  ];
});
const appName = (id: string) => apps.value.find((a) => a.id === id)?.name ?? "–";
const KIND: Record<string, string> = { purchase: "Purchase", renewal: "Renewal", trial_started: "Trial started", refund: "Refund", cancel: "Cancelled" };
const hue = (s: string) => [...s].reduce((a, c) => a + c.charCodeAt(0), 0) % 360;
function spark(d: number[]) {
  if (d.length < 2) return "";
  const max = Math.max(...d, 1);
  return d.map((v, i) => `${i ? "L" : "M"}${(i / (d.length - 1)) * 100},${30 - (v / max) * 26 - 2}`).join(" ");
}
onMounted(load);
</script>

<template>
  <div class="wrap">
    <div class="head">
      <div><h2>Your apps</h2><div class="muted">{{ apps.length }} app{{ apps.length === 1 ? "" : "s" }} · last 30 days</div></div>
      <div class="actions">
        <el-radio-group v-model="env" @change="load">
          <el-radio-button value="release">Release</el-radio-button>
          <el-radio-button value="debug">Debug</el-radio-button>
        </el-radio-group>
        <el-button type="primary" @click="dialog = true">+ New app</el-button>
      </div>
    </div>

    <el-empty v-if="!apps.length" description="No apps yet. Create your first one." />
    <div v-if="apps.length" class="stats">
      <StatCard v-for="c in cards" :key="c.title" v-bind="c" />
    </div>

    <h3 v-if="apps.length" class="sec">Apps</h3>
    <div class="grid">
      <div v-for="a in apps" :key="a.id" class="app" @click="router.push(`/apps/${a.id}`)">
        <div class="app-top">
          <div class="avatar" :style="{ background: `hsl(${hue(a.name)} 70% 55%)` }">{{ a.name.slice(0, 1).toUpperCase() }}</div>
          <div class="app-name">{{ a.name }}<div class="key">{{ a.bundle_id || a.app_key }}</div></div>
          <button class="del" title="Delete app" @click.stop="removeApp(a)">
            <svg width="16" height="16" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round"><path d="M3 6h18M8 6V4h8v2M19 6l-1 14H6L5 6M10 11v6M14 11v6" /></svg>
          </button>
        </div>
        <div v-if="stats[a.id]" class="nums">
          <div><b>{{ stats[a.id].total_users }}</b><span>users</span></div>
          <div><b>{{ stats[a.id].dau }}</b><span>DAU</span></div>
          <div><b>{{ stats[a.id].new_today }}</b><span>new today</span></div>
          <div><b>{{ money(revenue[a.id] ?? 0, 0) }}</b><span>net revenue</span></div>
        </div>
        <svg v-if="sparks[a.id]?.length" class="spark" viewBox="0 0 100 30" preserveAspectRatio="none">
          <path :d="spark(sparks[a.id]) + ' L100,30 L0,30 Z'" fill="var(--sh-accent)" opacity=".1" />
          <path :d="spark(sparks[a.id])" fill="none" stroke="var(--sh-accent)" stroke-width="1.6" vector-effect="non-scaling-stroke" />
        </svg>
        <div class="foot muted">Active users, last 14 days</div>
      </div>
    </div>

    <template v-if="apps.length">
      <h3 class="sec">Recent transactions</h3>
      <el-card shadow="never" body-style="padding: 4px 8px">
        <el-table :data="txns" size="default" style="cursor: pointer"
          @row-click="(r: any) => r.user_id && router.push(`/apps/${r.app_id}/users/${r.user_id}`)">
          <el-table-column label="User" min-width="120"><template #default="{ row }"><code v-if="row.user_id">{{ short(row.user_id) }}</code><span v-else class="muted">–</span></template></el-table-column>
          <el-table-column label="App" min-width="130"><template #default="{ row }">
            <span class="av2" :style="{ background: `hsl(${hue(appName(row.app_id))} 70% 55%)` }">{{ appName(row.app_id).slice(0, 1) }}</span>{{ appName(row.app_id) }}
          </template></el-table-column>
          <el-table-column label="Store" min-width="110"><template #default="{ row }">{{ stores[row.user_id] ?? "–" }}</template></el-table-column>
          <el-table-column prop="product_id" label="Product" min-width="150" show-overflow-tooltip />
          <el-table-column label="Purchased" width="120"><template #default="{ row }">{{ rel(row.created_at) }}</template></el-table-column>
          <el-table-column label="Revenue" width="100" align="right"><template #default="{ row }">{{ Number(row.amount_usd) > 0 ? money(row.amount_usd) : "–" }}</template></el-table-column>
          <el-table-column label="Type" width="130"><template #default="{ row }"><el-tag :type="(kindTag[row.kind] as any)" size="small">{{ KIND[row.kind] ?? row.kind }}</el-tag></template></el-table-column>
        </el-table>
        <div v-if="!txns.length" class="muted" style="padding: 28px; text-align: center">No transactions yet</div>
      </el-card>
    </template>

    <el-dialog v-model="dialog" :title="created ? `Set up ${created.name}` : 'New app'" width="760px" top="5vh" class="setup-dialog" @closed="close">
      <template v-if="!created">
        <el-input v-model="name" placeholder="App name, e.g. Slowburn" @keyup.enter="create" />
      </template>
      <SetupGuide v-else :app-key="created.app_key" />
      <template #footer>
        <el-button v-if="!created" type="primary" @click="create">Create &amp; get app key</el-button>
        <el-button v-else type="primary" @click="close">Done</el-button>
      </template>
    </el-dialog>
  </div>
</template>

<style scoped>
.stats { display: grid; grid-template-columns: repeat(3, minmax(0, 1fr)); gap: 16px; margin-bottom: 28px; }
@media (max-width: 1000px) { .stats { grid-template-columns: repeat(2, minmax(0, 1fr)); } }
@media (max-width: 640px) { .stats { grid-template-columns: minmax(0, 1fr); } }
.sec { margin: 28px 0 14px; font-size: 18px; letter-spacing: -.02em; }
.av2 { display: inline-grid; place-items: center; width: 20px; height: 20px; border-radius: 6px; color: #fff; font-size: 11px; font-weight: 700; margin-right: 8px; vertical-align: middle; }
.wrap { max-width: 1240px; margin: 0 auto; }
.head { display: flex; align-items: flex-end; justify-content: space-between; gap: 16px; flex-wrap: wrap; margin-bottom: 20px; }
.head h2 { margin: 0 0 2px; font-size: 24px; }
.actions { display: flex; gap: 12px; align-items: center; }
.grid { display: grid; grid-template-columns: repeat(auto-fill, minmax(320px, 1fr)); gap: 16px; }
.app { background: var(--sh-card); border: 1px solid var(--sh-border); border-radius: 16px; padding: 18px; cursor: pointer; transition: border-color .15s, transform .15s, box-shadow .15s; position: relative; overflow: hidden; }
.app:hover { border-color: var(--sh-accent); transform: translateY(-2px); box-shadow: 0 10px 30px rgba(16, 24, 40, .08); }
.app-top { display: flex; align-items: center; gap: 12px; margin-bottom: 16px; }
.avatar { width: 40px; height: 40px; border-radius: 12px; display: grid; place-items: center; color: #fff; font-weight: 700; font-size: 18px; }
.app-name { font-weight: 650; font-size: 16px; min-width: 0; flex: 1; }
.del { margin-left: auto; width: 30px; height: 30px; display: grid; place-items: center; border: none; background: none; color: var(--sh-muted); border-radius: 8px; cursor: pointer; opacity: 0; transition: opacity .15s; }
.app:hover .del, .del:focus-visible { opacity: 1; }
.del:hover { color: #e0436a; background: rgba(239, 91, 123, .12); }
@media (hover: none) { .del { opacity: 1; } }
.key { font-size: 11.5px; color: var(--sh-muted); font-weight: 400; overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
.nums { display: grid; grid-template-columns: repeat(4, 1fr); gap: 8px; margin-bottom: 14px; }
.nums b { display: block; font-size: 19px; letter-spacing: -.02em; font-variant-numeric: tabular-nums; }
.nums span { font-size: 11px; color: var(--sh-muted); }
.spark { width: 100%; height: 44px; display: block; }
.foot { font-size: 11px; margin-top: 6px; }
</style>
