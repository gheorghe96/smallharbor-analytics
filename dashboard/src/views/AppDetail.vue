<script setup lang="ts">
import { ref, watch, onMounted } from "vue";
import { useRouter } from "vue-router";
import { ElMessage, ElMessageBox } from "element-plus";
import { supabase } from "../supabase";
import SetupGuide from "../components/SetupGuide.vue";
import OverviewTab from "../tabs/OverviewTab.vue";
import RevenueTab from "../tabs/RevenueTab.vue";
import SubscriptionsTab from "../tabs/SubscriptionsTab.vue";
import NotificationsTab from "../tabs/NotificationsTab.vue";
import RetentionTab from "../tabs/RetentionTab.vue";
import EventsTab from "../tabs/EventsTab.vue";
import FunnelTab from "../tabs/FunnelTab.vue";
import UsersTab from "../tabs/UsersTab.vue";
import LiveTab from "../tabs/LiveTab.vue";
import { env } from "../env";

const props = defineProps<{ id: string }>();
const router = useRouter();
const app = ref<any>(null);
const days = ref(30);
const tab = ref(localStorage.getItem("sh-tab") || "overview");

onMounted(async () => {
  app.value = (await supabase.from("analytics_apps").select("*").eq("id", props.id).single()).data;
});
watch(tab, (t) => localStorage.setItem("sh-tab", t));

async function remove() {
  await ElMessageBox.confirm(`Delete "${app.value.name}" and ALL its users, events and purchases? This cannot be undone.`, "Delete app", { type: "warning" });
  const { error } = await supabase.from("analytics_apps").delete().eq("id", props.id);
  if (error) return ElMessage.error(error.message);
  router.push("/");
}
</script>

<template>
  <div v-if="app" style="max-width: 1200px; margin: 0 auto">
    <div style="display: flex; align-items: center; gap: 12px; margin-bottom: 12px; flex-wrap: wrap">
      <el-button link @click="router.push('/')">← Apps</el-button>
      <h2 style="margin: 0; flex: 1">{{ app.name }}</h2>
      <el-radio-group v-model="env">
        <el-radio-button value="release">Release</el-radio-button>
        <el-radio-button value="debug">Debug</el-radio-button>
      </el-radio-group>
      <el-select v-model="days" style="width: 130px">
        <el-option :value="7" label="Last 7 days" /><el-option :value="30" label="Last 30 days" /><el-option :value="90" label="Last 90 days" />
      </el-select>
    </div>

    <el-tabs v-model="tab">
      <el-tab-pane label="Overview" name="overview" lazy><OverviewTab :id="id" :days="days" /></el-tab-pane>
      <el-tab-pane label="Revenue" name="revenue" lazy><RevenueTab :id="id" :days="days" /></el-tab-pane>
      <el-tab-pane label="Subscriptions" name="subscriptions" lazy><SubscriptionsTab :id="id" :days="days" /></el-tab-pane>
      <el-tab-pane label="Notifications" name="notifications" lazy><NotificationsTab :id="id" :days="days" /></el-tab-pane>
      <el-tab-pane label="Retention" name="retention" lazy><RetentionTab :id="id" :days="days" /></el-tab-pane>
      <el-tab-pane label="Events & screens" name="events" lazy><EventsTab :id="id" :days="days" /></el-tab-pane>
      <el-tab-pane label="Funnel" name="funnel" lazy><FunnelTab :id="id" :days="days" /></el-tab-pane>
      <el-tab-pane label="Users" name="users" lazy><UsersTab :id="id" /></el-tab-pane>
      <el-tab-pane label="Live" name="live" lazy><LiveTab :id="id" /></el-tab-pane>
      <el-tab-pane label="Setup" name="setup" lazy>
        <el-card><SetupGuide :app-key="app.app_key" />
          <el-divider />
          <el-button type="danger" plain @click="remove">Delete app…</el-button>
        </el-card>
      </el-tab-pane>
    </el-tabs>
  </div>
</template>
