<script setup lang="ts">
import { ref, onMounted } from "vue";
import { useRouter } from "vue-router";
import { supabase } from "../supabase";

const props = defineProps<{ id: string; userId: string }>();
const router = useRouter();
const user = ref<any>(null);
const events = ref<any[]>([]);

onMounted(async () => {
  user.value = (await supabase.from("analytics_users").select("*").eq("app_id", props.id).eq("user_id", props.userId).single()).data;
  events.value = (await supabase.from("analytics_events").select("*").eq("app_id", props.id).eq("user_id", props.userId)
    .order("created_at", { ascending: false }).limit(300)).data ?? [];
});
const fmt = (s: string) => new Date(s).toLocaleString();
</script>

<template>
  <div v-if="user" style="max-width: 900px; margin: 0 auto">
    <el-button link @click="router.push(`/apps/${id}`)">← Back</el-button>
    <h2 style="margin-top: 4px">User <code>{{ user.user_id.slice(0, 8) }}</code></h2>
    <el-card style="margin-bottom: 16px">
      <el-descriptions :column="2" size="small" border>
        <el-descriptions-item label="User ID">{{ user.user_id }}</el-descriptions-item>
        <el-descriptions-item label="Last seen">{{ fmt(user.last_seen) }}</el-descriptions-item>
        <el-descriptions-item label="First seen">{{ fmt(user.first_seen) }}</el-descriptions-item>
        <el-descriptions-item label="Sessions">{{ user.session_count }}</el-descriptions-item>
        <el-descriptions-item label="Platform">{{ user.platform }} {{ user.os_version }}</el-descriptions-item>
        <el-descriptions-item label="Device">{{ user.device_model || "–" }}</el-descriptions-item>
        <el-descriptions-item label="App version">{{ user.app_version || "–" }}</el-descriptions-item>
        <el-descriptions-item label="Country / locale">{{ user.country || "–" }} / {{ user.locale || "–" }}</el-descriptions-item>
        <el-descriptions-item label="Properties" :span="2"><code>{{ JSON.stringify(user.props) }}</code></el-descriptions-item>
      </el-descriptions>
    </el-card>
    <el-card header="Activity (latest 300)">
      <el-table :data="events" size="small">
        <el-table-column label="Time" width="170"><template #default="{ row }">{{ fmt(row.created_at) }}</template></el-table-column>
        <el-table-column prop="name" label="Event" width="170" />
        <el-table-column prop="screen" label="Screen" width="170" />
        <el-table-column label="Props"><template #default="{ row }"><code v-if="Object.keys(row.props).length">{{ JSON.stringify(row.props) }}</code></template></el-table-column>
      </el-table>
    </el-card>
  </div>
</template>
