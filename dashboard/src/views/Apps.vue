<script setup lang="ts">
import { ref, onMounted } from "vue";
import { useRouter } from "vue-router";
import { ElMessage } from "element-plus";
import { supabase } from "../supabase";
import SetupGuide from "../components/SetupGuide.vue";

const router = useRouter();
const apps = ref<any[]>([]);
const stats = ref<Record<string, any>>({});
import { env } from "../env";
const dialog = ref(false); const name = ref(""); const created = ref<any>(null);

async function load() {
  const { data } = await supabase.from("analytics_apps").select("*").order("created_at");
  apps.value = data ?? [];
  for (const a of apps.value) {
    const { data: s } = await supabase.rpc("analytics_app_summary", { p_app: a.id, p_env: env.value });
    stats.value[a.id] = s?.[0];
  }
}
async function create() {
  if (!name.value.trim()) return;
  const { data, error } = await supabase.from("analytics_apps").insert({ name: name.value.trim() }).select().single();
  if (error) return ElMessage.error(error.message);
  created.value = data; name.value = ""; await load();
}
function close() { dialog.value = false; created.value = null; }
onMounted(load);
</script>

<template>
  <div style="max-width: 1000px; margin: 0 auto">
    <div style="display: flex; align-items: center; margin-bottom: 16px">
      <h2 style="margin: 0; flex: 1">Apps</h2>
      <el-radio-group v-model="env" style="margin-right: 12px" @change="load">
        <el-radio-button value="release">Release</el-radio-button>
        <el-radio-button value="debug">Debug</el-radio-button>
      </el-radio-group>
      <el-button type="primary" @click="dialog = true">New app</el-button>
    </div>
    <el-empty v-if="!apps.length" description="No apps yet. Create your first one." />
    <el-row :gutter="16">
      <el-col v-for="a in apps" :key="a.id" :xs="24" :sm="12" :md="8" style="margin-bottom: 16px">
        <el-card shadow="hover" style="cursor: pointer" @click="router.push(`/apps/${a.id}`)">
          <div style="font-weight: 600; font-size: 16px">{{ a.name }}</div>
          <div style="color: #909399; font-size: 12px; margin-bottom: 10px">{{ a.app_key }}</div>
          <div v-if="stats[a.id]" style="display: flex; gap: 20px">
            <div><b>{{ stats[a.id].total_users }}</b><div class="l">users</div></div>
            <div><b>{{ stats[a.id].dau }}</b><div class="l">DAU</div></div>
            <div><b>{{ stats[a.id].new_today }}</b><div class="l">new today</div></div>
          </div>
        </el-card>
      </el-col>
    </el-row>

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

<style scoped>.l { font-size: 11px; color: #909399; text-transform: uppercase }</style>
<style>
/* Keep the dialog inside the window: header and Done button stay visible, body scrolls. */
.setup-dialog { max-width: 94vw; }
.setup-dialog .el-dialog__body { max-height: 68vh; overflow-y: auto; padding-right: 8px; }
</style>
