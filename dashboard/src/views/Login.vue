<script setup lang="ts">
import { ref, onMounted } from "vue";
import { useRouter } from "vue-router";
import { ElMessage } from "element-plus";
import { supabase, SUPABASE_URL } from "../supabase";
import { getProject, probeProject } from "../project";

const router = useRouter();
const github_on = ref(false);
const host = SUPABASE_URL.replace(/^https?:\/\//, "");
onMounted(async () => { const p = getProject(); if (p) { const r = await probeProject(p); github_on.value = r.ok && r.github; } });
const email = ref(""); const password = ref(""); const busy = ref(false);
async function github() {
  const { error } = await supabase.auth.signInWithOAuth({
    provider: "github",
    options: { redirectTo: window.location.origin + import.meta.env.BASE_URL },
  });
  if (error) ElMessage.error(error.message);
}
async function submit() {
  busy.value = true;
  const { error } = await supabase.auth.signInWithPassword({ email: email.value, password: password.value });
  busy.value = false;
  if (error) ElMessage.error(error.message); else router.push("/");
}
</script>

<template>
  <div class="login">
    <div class="panel">
      <div class="logo">⚓</div>
      <h2>Smallharbor Analytics</h2>
      <p class="muted">Product analytics and subscription revenue for your apps.</p>
      <template v-if="github_on">
        <el-button type="primary" size="large" style="width: 100%" @click="github">Continue with GitHub</el-button>
        <el-divider><span class="muted" style="font-size: 12px">or with email</span></el-divider>
      </template>
      <el-form @submit.prevent="submit" label-position="top">
        <el-form-item label="Email"><el-input v-model="email" size="large" type="email" autocomplete="username" /></el-form-item>
        <el-form-item label="Password"><el-input v-model="password" size="large" type="password" show-password autocomplete="current-password" @keyup.enter="submit" /></el-form-item>
        <el-button type="primary" :loading="busy" size="large" style="width: 100%" @click="submit">Sign in</el-button>
      </el-form>
      <p class="muted" style="font-size: 12px; margin: 16px 0 0">Project <code>{{ host }}</code> · <router-link to="/connect">change</router-link></p>
    </div>
  </div>
</template>

<style scoped>
.login { min-height: 100vh; display: grid; place-items: center; padding: 24px; box-sizing: border-box;
  background: radial-gradient(900px 500px at 15% -10%, var(--sh-accent-soft), transparent 60%), radial-gradient(700px 420px at 100% 110%, rgba(22, 179, 148, .10), transparent 60%); }
.panel { width: 100%; max-width: 380px; background: var(--sh-card); border: 1px solid var(--sh-border); border-radius: 20px; padding: 32px 28px; box-shadow: 0 20px 50px rgba(16, 24, 40, .08); }
.logo { width: 44px; height: 44px; display: grid; place-items: center; background: var(--sh-accent); color: #fff; border-radius: 12px; font-size: 22px; }
h2 { margin: 16px 0 4px; font-size: 22px; }
p { margin: 0 0 22px; font-size: 14px; }
</style>
