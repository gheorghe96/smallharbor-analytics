<script setup lang="ts">
import { ref, computed, watch, onMounted } from "vue";
import { useRouter } from "vue-router";
import { ElMessage, ElMessageBox } from "element-plus";
import { supabase } from "../supabase";
import Chart from "../components/Chart.vue";
import SetupGuide from "../components/SetupGuide.vue";
import { env } from "../env";

const props = defineProps<{ id: string }>();
const router = useRouter();
const app = ref<any>(null);
const summary = ref<any>(null);
const days = ref(30);
const daily = ref<any[]>([]);
const events = ref<any[]>([]);
const screens = ref<any[]>([]);
const funnelSteps = ref("onboarding_1, onboarding_2, onboarding_3, paywall, purchase_completed");
const funnel = ref<any[]>([]);
const users = ref<any[]>([]);
const userCount = ref(0);
const page = ref(1); const pageSize = 25;
const tab = ref("overview");

async function loadAll() {
  const { data: a } = await supabase.from("analytics_apps").select("*").eq("id", props.id).single();
  app.value = a;
  summary.value = (await supabase.rpc("analytics_app_summary", { p_app: props.id, p_env: env.value })).data?.[0];
  daily.value = (await supabase.rpc("analytics_daily_stats", { p_app: props.id, p_days: days.value, p_env: env.value })).data ?? [];
  events.value = (await supabase.rpc("analytics_top_events", { p_app: props.id, p_days: days.value, p_env: env.value })).data ?? [];
  screens.value = (await supabase.rpc("analytics_top_screens", { p_app: props.id, p_days: days.value, p_env: env.value })).data ?? [];
  await loadFunnel();
}
async function loadFunnel() {
  const steps = funnelSteps.value.split(",").map((s) => s.trim()).filter(Boolean);
  funnel.value = steps.length ? (await supabase.rpc("analytics_funnel", { p_app: props.id, p_steps: steps, p_days: days.value, p_env: env.value })).data ?? [] : [];
}
async function loadUsers() {
  const from = (page.value - 1) * pageSize;
  const { data, count } = await supabase.from("analytics_users").select("*", { count: "exact" })
    .eq("app_id", props.id).eq("environment", env.value).order("last_seen", { ascending: false }).range(from, from + pageSize - 1);
  users.value = data ?? []; userCount.value = count ?? 0;
}
onMounted(() => { loadAll(); loadUsers(); });
watch(days, loadAll);
watch(env, () => { page.value = 1; loadAll(); loadUsers(); });
watch(page, loadUsers);

const chartOption = computed(() => ({
  tooltip: { trigger: "axis" }, legend: { data: ["Active users", "New users"] },
  grid: { left: 40, right: 16, top: 36, bottom: 24 },
  xAxis: { type: "category", data: daily.value.map((d) => d.day.slice(5)) },
  yAxis: { type: "value", minInterval: 1 },
  series: [
    { name: "Active users", type: "line", smooth: true, data: daily.value.map((d) => d.active_users), areaStyle: { opacity: 0.1 } },
    { name: "New users", type: "bar", data: daily.value.map((d) => d.new_users) },
  ],
}));
const funnelOption = computed(() => ({
  tooltip: {}, grid: { left: 10, right: 40, top: 10, bottom: 20, containLabel: true },
  xAxis: { type: "value" },
  yAxis: { type: "category", inverse: true, data: funnel.value.map((f) => f.name) },
  series: [{ type: "bar", data: funnel.value.map((f) => f.users), label: { show: true, position: "right" } }],
}));

const rel = (iso: string) => {
  const s = (Date.now() - new Date(iso).getTime()) / 1000;
  if (s < 90) return "just now";
  if (s < 5400) return Math.round(s / 60) + " min ago";
  if (s < 129600) return Math.round(s / 3600) + " h ago";
  return Math.round(s / 86400) + " d ago";
};
async function remove() {
  await ElMessageBox.confirm(`Delete "${app.value.name}" and ALL its users and events? This cannot be undone.`, "Delete app", { type: "warning" });
  const { error } = await supabase.from("analytics_apps").delete().eq("id", props.id);
  if (error) return ElMessage.error(error.message);
  router.push("/");
}
</script>

<template>
  <div v-if="app" style="max-width: 1100px; margin: 0 auto">
    <div style="display: flex; align-items: center; gap: 12px; margin-bottom: 12px">
      <el-button link @click="router.push('/')">← Apps</el-button>
      <h2 style="margin: 0; flex: 1">{{ app.name }}</h2>
      <el-radio-group v-model="env" size="default">
        <el-radio-button value="release">Release</el-radio-button>
        <el-radio-button value="debug">Debug</el-radio-button>
      </el-radio-group>
      <el-select v-model="days" style="width: 130px">
        <el-option :value="7" label="Last 7 days" /><el-option :value="30" label="Last 30 days" /><el-option :value="90" label="Last 90 days" />
      </el-select>
    </div>

    <el-tabs v-model="tab">
      <el-tab-pane label="Overview" name="overview">
        <div v-if="summary" class="kpis">
          <div class="kpi"><div class="v">{{ summary.total_users }}</div><div class="l">Total users</div></div>
          <div class="kpi"><div class="v">{{ summary.new_today }}</div><div class="l">New today</div></div>
          <div class="kpi"><div class="v">{{ summary.dau }}</div><div class="l">DAU (24h)</div></div>
          <div class="kpi"><div class="v">{{ summary.wau }}</div><div class="l">WAU (7d)</div></div>
          <div class="kpi"><div class="v">{{ summary.mau }}</div><div class="l">MAU (30d)</div></div>
          <div class="kpi"><div class="v">{{ summary.events_today }}</div><div class="l">Events today</div></div>
        </div>
        <el-card><Chart :option="chartOption" /></el-card>
      </el-tab-pane>

      <el-tab-pane label="Events & screens" name="events">
        <el-row :gutter="16">
          <el-col :md="12" :xs="24"><el-card header="Events">
            <el-table :data="events" size="small" max-height="460"><el-table-column prop="name" label="Event" /><el-table-column prop="total" label="Count" width="90" /><el-table-column prop="users" label="Users" width="80" /></el-table>
          </el-card></el-col>
          <el-col :md="12" :xs="24"><el-card header="Screens">
            <el-table :data="screens" size="small" max-height="460"><el-table-column prop="screen" label="Screen" /><el-table-column prop="views" label="Views" width="90" /><el-table-column prop="users" label="Users" width="80" /></el-table>
          </el-card></el-col>
        </el-row>
      </el-tab-pane>

      <el-tab-pane label="Funnel" name="funnel">
        <el-card>
          <div style="display: flex; gap: 8px; margin-bottom: 12px">
            <el-input v-model="funnelSteps" placeholder="comma separated screens/events, in order" />
            <el-button type="primary" @click="loadFunnel">Update</el-button>
          </div>
          <Chart :option="funnelOption" :height="Math.max(160, funnel.length * 48)" />
          <el-table :data="funnel" size="small" style="margin-top: 8px">
            <el-table-column prop="step" label="#" width="50" /><el-table-column prop="name" label="Step" />
            <el-table-column prop="users" label="Users" width="90" />
            <el-table-column label="From first" width="110"><template #default="{ row }">{{ funnel[0]?.users ? Math.round((row.users / funnel[0].users) * 100) + "%" : "–" }}</template></el-table-column>
          </el-table>
        </el-card>
      </el-tab-pane>

      <el-tab-pane label="Users" name="users">
        <el-card>
          <el-table :data="users" size="small" @row-click="(r: any) => router.push(`/apps/${id}/users/${r.user_id}`)" style="cursor: pointer">
            <el-table-column label="User" min-width="130"><template #default="{ row }"><code>{{ row.user_id.slice(0, 8) }}</code></template></el-table-column>
            <el-table-column label="Last seen" width="120"><template #default="{ row }">{{ rel(row.last_seen) }}</template></el-table-column>
            <el-table-column label="First seen" width="120"><template #default="{ row }">{{ new Date(row.first_seen).toLocaleDateString() }}</template></el-table-column>
            <el-table-column prop="platform" label="OS" width="80" />
            <el-table-column prop="app_version" label="Version" width="90" />
            <el-table-column prop="country" label="Country" width="80" />
            <el-table-column prop="session_count" label="Sessions" width="90" />
          </el-table>
          <el-pagination v-model:current-page="page" :page-size="pageSize" :total="userCount" layout="prev, pager, next, total" style="margin-top: 12px" />
        </el-card>
      </el-tab-pane>

      <el-tab-pane label="Setup" name="setup">
        <el-card><SetupGuide :app-key="app.app_key" />
          <el-divider />
          <el-button type="danger" plain @click="remove">Delete app…</el-button>
        </el-card>
      </el-tab-pane>
    </el-tabs>
  </div>
</template>
