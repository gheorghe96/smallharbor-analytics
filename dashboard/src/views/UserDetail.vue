<script setup lang="ts">
import { ref, computed, onMounted } from "vue";
import { useRouter } from "vue-router";
import { supabase } from "../supabase";
import { fmtTime, money, PURCHASE_NAMES, kindTag } from "../api";

const props = defineProps<{ id: string; userId: string }>();
const router = useRouter();
const user = ref<any>(null);
const events = ref<any[]>([]);
const purchases = ref<any[]>([]);
const filter = ref("");
const hideLifecycle = ref(true);

onMounted(async () => {
  const q = (t: string) => supabase.from(t).select("*").eq("app_id", props.id).eq("user_id", props.userId);
  user.value = (await q("analytics_users").single()).data;
  events.value = (await q("analytics_events").order("created_at", { ascending: false }).limit(500)).data ?? [];
  purchases.value = (await q("analytics_purchases").order("created_at", { ascending: false })).data ?? [];
});
const LIFECYCLE = ["app_foreground", "app_background"];
const shown = computed(() => events.value.filter((e) =>
  (!hideLifecycle.value || !LIFECYCLE.includes(e.name)) &&
  (!filter.value || e.name.includes(filter.value) || (e.screen ?? "").includes(filter.value))));
const sessions = computed(() => new Set(events.value.map((e) => e.session_id).filter(Boolean)).size);
const rowClass = ({ row }: any) => (PURCHASE_NAMES.includes(row.name) ? "purchase-row" : row.name === "session_start" ? "session-row" : "");
</script>

<template>
  <div v-if="user" style="max-width: 1000px; margin: 0 auto">
    <el-button link @click="router.push(`/apps/${id}`)">← Back</el-button>
    <h2 style="margin-top: 4px">
      User <code>{{ user.user_id.slice(0, 8) }}</code>
      <span v-if="user.external_id" style="color: var(--sh-muted); font-weight: 400"> · {{ user.external_id }}</span>
      <el-tag v-if="user.revenue_usd > 0" type="success" style="margin-left: 8px">Paying · {{ money(user.revenue_usd) }}</el-tag>
      <el-tag v-if="user.environment === 'debug'" type="info" style="margin-left: 8px">Debug</el-tag>
    </h2>
    <el-card style="margin-bottom: 16px">
      <el-descriptions :column="2" size="small" border>
        <el-descriptions-item label="User ID">{{ user.user_id }}</el-descriptions-item>
        <el-descriptions-item label="Account ID">{{ user.external_id || "–" }}</el-descriptions-item>
        <el-descriptions-item label="First seen">{{ fmtTime(user.first_seen) }}</el-descriptions-item>
        <el-descriptions-item label="Last seen">{{ fmtTime(user.last_seen) }}</el-descriptions-item>
        <el-descriptions-item label="Sessions">{{ user.session_count }}</el-descriptions-item>
        <el-descriptions-item label="Lifetime value">{{ money(user.revenue_usd) }} · {{ user.purchase_count }} payment{{ user.purchase_count === 1 ? "" : "s" }}</el-descriptions-item>
        <el-descriptions-item label="Platform">{{ user.platform }} {{ user.os_version }}</el-descriptions-item>
        <el-descriptions-item label="Device">{{ user.device_model || "–" }}</el-descriptions-item>
        <el-descriptions-item label="App version">{{ user.app_version || "–" }}</el-descriptions-item>
        <el-descriptions-item label="Country / locale">{{ user.country || "–" }} / {{ user.locale || "–" }}</el-descriptions-item>
        <el-descriptions-item label="Properties" :span="2"><code>{{ JSON.stringify(user.props) }}</code></el-descriptions-item>
      </el-descriptions>
    </el-card>

    <el-card v-if="purchases.length" header="Purchases" style="margin-bottom: 16px">
      <el-table :data="purchases" size="small">
        <el-table-column label="Time" width="170"><template #default="{ row }">{{ fmtTime(row.created_at) }}</template></el-table-column>
        <el-table-column label="Type" width="120"><template #default="{ row }"><el-tag :type="(kindTag[row.kind] as any)" size="small">{{ row.kind }}</el-tag></template></el-table-column>
        <el-table-column prop="product_id" label="Product" />
        <el-table-column label="Amount" width="130"><template #default="{ row }">{{ Number(row.amount).toLocaleString() }} {{ row.currency }}</template></el-table-column>
        <el-table-column label="≈ USD" width="90"><template #default="{ row }">{{ money(row.amount_usd) }}</template></el-table-column>
        <el-table-column prop="source" label="Source" width="110" />
      </el-table>
    </el-card>

    <el-card>
      <template #header>
        <div style="display: flex; align-items: center; gap: 12px">
          <span style="flex: 1">Activity timeline · {{ sessions }} sessions in the latest {{ events.length }} events</span>
          <el-input v-model="filter" placeholder="Filter" clearable size="small" style="width: 160px" />
          <el-checkbox v-model="hideLifecycle">Hide foreground/background</el-checkbox>
        </div>
      </template>
      <el-table :data="shown" size="small" :row-class-name="rowClass">
        <el-table-column label="Time" width="170"><template #default="{ row }">{{ fmtTime(row.created_at) }}</template></el-table-column>
        <el-table-column prop="name" label="Event" width="170" />
        <el-table-column prop="screen" label="Screen" width="160" />
        <el-table-column label="Props"><template #default="{ row }"><code v-if="Object.keys(row.props).length">{{ JSON.stringify(row.props) }}</code></template></el-table-column>
      </el-table>
    </el-card>
  </div>
</template>

<style>
.el-table .purchase-row { --el-table-tr-bg-color: #f0f9eb; font-weight: 600; }
.el-table .session-row { --el-table-tr-bg-color: #f4f4f5; }
</style>
