<script setup lang="ts">
import { ref, onMounted } from "vue";
import { useRouter } from "vue-router";
import { ElMessage } from "element-plus";
import { supabase } from "../supabase";
import { rpc, money } from "../api";
import SetupGuide from "../components/SetupGuide.vue";
import { env } from "../env";

const router = useRouter();
const apps = ref<any[]>([]);
const stats = ref<Record<string, any>>({});
const sparks = ref<Record<string, number[]>>({});
const revenue = ref<Record<string, number>>({});
const dialog = ref(false); const name = ref(""); const created = ref<any>(null);

async function load() {
  const { data } = await supabase.from("analytics_apps").select("*").order("created_at");
  apps.value = data ?? [];
  await Promise.all(apps.value.map(async (a) => {
    const arg = { p_app: a.id, p_env: env.value };
    const [s, d, r] = await Promise.all([
      rpc("analytics_app_summary", arg),
      rpc("analytics_daily_stats", { ...arg, p_days: 14 }),
      rpc("analytics_revenue_summary", { ...arg, p_days: 30 }),
    ]);
    stats.value[a.id] = s[0];
    sparks.value[a.id] = d.map((x) => Number(x.active_users));
    revenue.value[a.id] = r[0] ? Number(r[0].revenue_usd) - Number(r[0].refunds_usd) : 0;
  }));
}
async function create() {
  if (!name.value.trim()) return;
  const { data, error } = await supabase.from("analytics_apps").insert({ name: name.value.trim() }).select().single();
  if (error) return ElMessage.error(error.message);
  created.value = data; name.value = ""; await load();
}
function close() { dialog.value = false; created.value = null; }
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
    <div class="grid">
      <div v-for="a in apps" :key="a.id" class="app" @click="router.push(`/apps/${a.id}`)">
        <div class="app-top">
          <div class="avatar" :style="{ background: `hsl(${hue(a.name)} 70% 55%)` }">{{ a.name.slice(0, 1).toUpperCase() }}</div>
          <div class="app-name">{{ a.name }}<div class="key">{{ a.bundle_id || a.app_key }}</div></div>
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
.wrap { max-width: 1100px; margin: 0 auto; }
.head { display: flex; align-items: flex-end; justify-content: space-between; gap: 16px; flex-wrap: wrap; margin-bottom: 20px; }
.head h2 { margin: 0 0 2px; font-size: 24px; }
.actions { display: flex; gap: 12px; align-items: center; }
.grid { display: grid; grid-template-columns: repeat(auto-fill, minmax(320px, 1fr)); gap: 16px; }
.app { background: var(--sh-card); border: 1px solid var(--sh-border); border-radius: 16px; padding: 18px; cursor: pointer; transition: border-color .15s, transform .15s, box-shadow .15s; position: relative; overflow: hidden; }
.app:hover { border-color: var(--sh-accent); transform: translateY(-2px); box-shadow: 0 10px 30px rgba(16, 24, 40, .08); }
.app-top { display: flex; align-items: center; gap: 12px; margin-bottom: 16px; }
.avatar { width: 40px; height: 40px; border-radius: 12px; display: grid; place-items: center; color: #fff; font-weight: 700; font-size: 18px; }
.app-name { font-weight: 650; font-size: 16px; min-width: 0; }
.key { font-size: 11.5px; color: var(--sh-muted); font-weight: 400; overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
.nums { display: grid; grid-template-columns: repeat(4, 1fr); gap: 8px; margin-bottom: 14px; }
.nums b { display: block; font-size: 19px; letter-spacing: -.02em; font-variant-numeric: tabular-nums; }
.nums span { font-size: 11px; color: var(--sh-muted); }
.spark { width: 100%; height: 44px; display: block; }
.foot { font-size: 11px; margin-top: 6px; }
</style>
