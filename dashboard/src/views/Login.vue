<script setup lang="ts">
import { ref } from "vue";
import { useRouter } from "vue-router";
import { ElMessage } from "element-plus";
import { supabase } from "../supabase";

const router = useRouter();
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
  <div style="max-width: 360px; margin: 12vh auto">
    <h2>⚓ Smallharbor Analytics</h2>
    <el-button type="primary" style="width: 100%; margin-bottom: 16px" @click="github">Sign in with GitHub</el-button>
    <el-divider>or email</el-divider>
    <el-form @submit.prevent="submit" label-position="top">
      <el-form-item label="Email"><el-input v-model="email" type="email" autocomplete="username" /></el-form-item>
      <el-form-item label="Password"><el-input v-model="password" type="password" show-password autocomplete="current-password" @keyup.enter="submit" /></el-form-item>
      <el-button :loading="busy" style="width: 100%" @click="submit">Sign in</el-button>
    </el-form>
  </div>
</template>
