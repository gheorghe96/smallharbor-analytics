<script setup lang="ts">
import { ref, onMounted } from "vue";
import { useRouter } from "vue-router";
import { supabase } from "./supabase";

const router = useRouter();
const email = ref<string | null>(null);
onMounted(() => {
  supabase.auth.onAuthStateChange((_e, s) => { email.value = s?.user.email ?? null; });
});
async function signOut() { await supabase.auth.signOut(); router.push("/login"); }
</script>

<template>
  <el-container style="min-height: 100vh">
    <el-header v-if="email" class="bar">
      <router-link to="/" class="brand">⚓ Smallharbor Analytics</router-link>
      <span class="spacer" />
      <span class="who">{{ email }}</span>
      <el-button size="small" @click="signOut">Sign out</el-button>
    </el-header>
    <el-main><router-view /></el-main>
  </el-container>
</template>

<style>
body { margin: 0; background: #f5f7fa; font-family: -apple-system, system-ui, sans-serif; }
.bar { display: flex; align-items: center; gap: 12px; background: #fff; border-bottom: 1px solid #e4e7ed; }
.brand { font-weight: 700; color: #1d2b3a; text-decoration: none; }
.spacer { flex: 1; }
.who { color: #909399; font-size: 13px; }
.kpis { display: grid; grid-template-columns: repeat(auto-fit, minmax(150px, 1fr)); gap: 12px; margin-bottom: 16px; }
.kpi { background: #fff; border-radius: 8px; padding: 14px 16px; border: 1px solid #e4e7ed; }
.kpi .v { font-size: 26px; font-weight: 700; color: #1d2b3a; }
.kpi .l { font-size: 12px; color: #909399; text-transform: uppercase; letter-spacing: .04em; }
pre.code { background: #1d2b3a; color: #e6edf3; padding: 12px 14px; border-radius: 8px; overflow: auto; font-size: 12.5px; }
</style>
<style>
.hint { margin: 10px 0 0; font-size: 12px; color: #909399; line-height: 1.5; }
</style>
