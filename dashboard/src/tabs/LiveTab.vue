<script setup lang="ts">
import { ref, watch, onMounted, onBeforeUnmount } from "vue";
import { useRouter } from "vue-router";
import { supabase } from "../supabase";
import { rel, short, PURCHASE_NAMES, kindTag } from "../api";
import { env } from "../env";

const props = defineProps<{ id: string }>();
const router = useRouter();
const rows = ref<any[]>([]);
const auto = ref(true);
const filter = ref("");
let timer: any;

async function load() {
  let qb = supabase.from("analytics_events").select("id, user_id, name, screen, props, created_at")
    .eq("app_id", props.id).eq("environment", env.value).order("created_at", { ascending: false }).limit(100);
  if (filter.value.trim()) qb = qb.ilike("name", `%${filter.value.trim()}%`);
  rows.value = (await qb).data ?? [];
}
function arm() { clearInterval(timer); if (auto.value) timer = setInterval(load, 5000); }
onMounted(() => { load(); arm(); });
onBeforeUnmount(() => clearInterval(timer));
watch([env, filter], load);
watch(auto, arm);
const compact = (p: any) => { const s = JSON.stringify(p); return s === "{}" ? "" : s.length > 140 ? s.slice(0, 140) + "…" : s; };
</script>

<template>
  <el-card>
    <template #header>
      <div style="display: flex; align-items: center; gap: 12px">
        <span class="grow"><i class="dot" :class="{ on: auto }" />Latest events</span>
        <el-input v-model="filter" placeholder="Filter by event name" clearable size="small" style="width: 220px" />
        <el-switch v-model="auto" active-text="Live (5 s)" />
        <el-button size="small" @click="load">Refresh</el-button>
      </div>
    </template>
    <el-table :data="rows" size="small" max-height="640" @row-click="(r: any) => router.push(`/apps/${id}/users/${r.user_id}`)" style="cursor: pointer">
      <el-table-column label="When" width="110"><template #default="{ row }">{{ rel(row.created_at) }}</template></el-table-column>
      <el-table-column label="Event" width="190"><template #default="{ row }">
        <el-tag v-if="PURCHASE_NAMES.includes(row.name)" :type="(kindTag[row.name] as any)" size="small">{{ row.name }}</el-tag><span v-else>{{ row.name }}</span>
      </template></el-table-column>
      <el-table-column prop="screen" label="Screen" width="160" />
      <el-table-column label="User" width="100"><template #default="{ row }"><code>{{ short(row.user_id) }}</code></template></el-table-column>
      <el-table-column label="Properties" min-width="200" show-overflow-tooltip><template #default="{ row }"><code v-if="compact(row.props)">{{ compact(row.props) }}</code></template></el-table-column>
    </el-table>
  </el-card>
</template>

<style scoped>
.dot { display: inline-block; width: 8px; height: 8px; border-radius: 50%; background: var(--sh-muted); margin-right: 8px; }
.dot.on { background: #16b394; box-shadow: 0 0 0 0 rgba(22, 179, 148, .6); animation: pulse 1.8s infinite; }
@keyframes pulse { 70% { box-shadow: 0 0 0 8px rgba(22, 179, 148, 0); } 100% { box-shadow: 0 0 0 0 rgba(22, 179, 148, 0); } }
</style>
