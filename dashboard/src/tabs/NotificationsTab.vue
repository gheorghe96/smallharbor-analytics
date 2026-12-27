<script setup lang="ts">
import { ref, watch, onMounted, computed } from "vue";
import { useRouter } from "vue-router";
import { ElMessage } from "element-plus";
import { supabase } from "../supabase";
import { rpc, fmtTime, rel, short } from "../api";
import { env } from "../env";

const props = defineProps<{ id: string; days: number }>();
const router = useRouter();
const s = ref<any>(null);
const rows = ref<any[]>([]);
const appKey = ref("");

async function load() {
  s.value = (await rpc("analytics_notifications_summary", { p_app: props.id, p_env: env.value }))[0];
  rows.value = await rpc("analytics_notifications_list", { p_app: props.id, p_env: env.value, p_limit: 200 });
  if (!appKey.value) {
    appKey.value = (await supabase.from("analytics_apps").select("app_key").eq("id", props.id).single()).data?.app_key ?? "";
  }
}
onMounted(load);
watch(env, load);

const url = computed(() => `${import.meta.env.VITE_SUPABASE_URL}/functions/v1/apple-notifications?appKey=${appKey.value}`);
async function copy() { await navigator.clipboard.writeText(url.value); ElMessage.success("Copied"); }

const tag: Record<string, string> = { recorded: "success", updated: "success", duplicate: "info", no_change: "info", ignored: "info", rejected: "danger", error: "danger" };
</script>

<template>
  <div v-if="s" class="kpis">
    <div class="kpi"><div class="v">{{ s.last_received ? rel(s.last_received) : "never" }}</div><div class="l">Last notification</div></div>
    <div class="kpi"><div class="v">{{ s.last_24h }}</div><div class="l">Received (24h)</div></div>
    <div class="kpi"><div class="v" :style="{ color: Number(s.failed_24h) > 0 ? 'var(--el-color-danger)' : undefined }">{{ s.failed_24h }}</div><div class="l">Failed (24h)</div></div>
    <div class="kpi"><div class="v">{{ s.total }}</div><div class="l">Total logged</div></div>
  </div>

  <el-card style="margin-bottom: 16px" header="App Store Server Notifications URL">
    <p class="hint" style="margin-top: 0">
      App Store Connect → your app → App Information → App Store Server Notifications: paste this URL for both
      <b>Production</b> and <b>Sandbox</b> and choose <b>Version 2</b>. Apple signs every notification; we verify it before using it.
      The app also needs a bundle id registered here (<code>analytics_apps.bundle_id</code>).
    </p>
    <div style="display: flex; gap: 8px">
      <el-input :model-value="url" readonly />
      <el-button @click="copy">Copy</el-button>
    </div>
  </el-card>

  <el-card header="Received from Apple">
    <el-table :data="rows" size="small" max-height="560"
      @row-click="(r: any) => r.user_id && router.push(`/apps/${id}/users/${r.user_id}`)" style="cursor: pointer">
      <el-table-column label="Time" width="170"><template #default="{ row }">{{ fmtTime(row.created_at) }}</template></el-table-column>
      <el-table-column label="Notification" min-width="200">
        <template #default="{ row }">{{ row.notification_type ?? "–" }}<span v-if="row.subtype" style="color: var(--el-text-color-secondary)"> · {{ row.subtype }}</span></template>
      </el-table-column>
      <el-table-column prop="product_id" label="Product" min-width="170" />
      <el-table-column label="Result" width="110"><template #default="{ row }"><el-tag :type="(tag[row.result] as any)" size="small">{{ row.result }}</el-tag></template></el-table-column>
      <el-table-column prop="detail" label="Detail" min-width="180" show-overflow-tooltip />
      <el-table-column label="Tries" width="70"><template #default="{ row }">{{ row.attempts > 1 ? row.attempts : "" }}</template></el-table-column>
      <el-table-column label="Subscription" width="120"><template #default="{ row }"><code v-if="row.original_transaction_id">{{ short(row.original_transaction_id) }}</code></template></el-table-column>
    </el-table>
    <p class="hint">
      <b>recorded</b>: new purchase or renewal stored · <b>updated</b>: subscription status changed · <b>duplicate</b>: already known
      (the app reported it first) · <b>ignored</b>: a notification type we don't act on · <b>rejected</b>: bad signature or wrong app
      (at most 50 rejections per hour are logged) · <b>error</b>: our side failed; Apple retries. Entries are kept 90 days.
    </p>
  </el-card>
</template>
