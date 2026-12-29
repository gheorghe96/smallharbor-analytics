<script setup lang="ts">
import { ref, onMounted } from "vue";
import { useRoute } from "vue-router";
import { ElMessage } from "element-plus";
import { getProject, saveProject, clearProject, probeProject, normalizeUrl } from "../project";

const route = useRoute();
const current = getProject();
const url = ref(current?.url ?? "");
const key = ref(current?.anonKey ?? "");
const busy = ref(false);
const error = ref("");

onMounted(() => {
  // The installer prints a link that pre-fills both fields: #/connect?url=...&key=...
  const q = route.query;
  if (typeof q.url === "string") url.value = q.url;
  if (typeof q.key === "string") key.value = q.key;
});

async function connect() {
  error.value = "";
  busy.value = true;
  const p = { url: normalizeUrl(url.value), anonKey: key.value.trim() };
  const r = await probeProject(p);
  busy.value = false;
  if (!r.ok) { error.value = r.error; return; }
  saveProject(p);
  ElMessage.success("Connected");
  // A fresh page load re-creates the client for the new project.
  window.location.assign(import.meta.env.BASE_URL + "#/login");
  window.location.reload();
}
function disconnect() { clearProject(); window.location.reload(); }
</script>

<template>
  <div class="wrap">
    <div class="panel">
      <div class="logo">⚓</div>
      <h2>Connect your project</h2>
      <p class="muted">
        Smallharbor runs in <b>your own Supabase project</b>, so your data never leaves your account. Run the installer once, then paste the two
        values it prints.
      </p>
      <pre class="code" style="margin: 0 0 18px">npx @smallharbor/cli init --project-ref YOUR_PROJECT_REF --email you@example.com</pre>
      <p class="note" style="margin: -6px 0 16px">
        <b>Project ref:</b> the 20 letters at the start of your project URL (<code>abcdefghijklmnopqrst</code>.supabase.co), also under Supabase → Project Settings → General → Reference ID.
        The URL and the publishable key are on the project's <b>Connect</b> button.
      </p>
      <el-form label-position="top" @submit.prevent="connect">
        <el-form-item label="Project URL"><el-input v-model="url" size="large" placeholder="https://abcdefgh.supabase.co" autocomplete="off" /></el-form-item>
        <el-form-item label="Anon / publishable key"><el-input v-model="key" size="large" placeholder="sb_publishable_… or eyJ…" autocomplete="off" @keyup.enter="connect" /></el-form-item>
        <el-alert v-if="error" type="error" :closable="false" :title="error" style="margin-bottom: 12px" />
        <el-button type="primary" size="large" :loading="busy" :disabled="!url || !key" style="width: 100%" @click="connect">Connect</el-button>
      </el-form>
      <p class="note">
        This browser stores the project URL, the public key and your sign-in session. The key is public by design (row level security protects the data),
        but you are trusting this page's code with your session. To avoid that, run the dashboard on your own machine:
        <code>npx @smallharbor/cli dashboard</code>.
      </p>
      <el-button v-if="current" text type="danger" @click="disconnect">Forget this project</el-button>
    </div>
  </div>
</template>

<style scoped>
.wrap { min-height: 100vh; display: grid; place-items: center; padding: 24px; box-sizing: border-box;
  background: radial-gradient(900px 500px at 15% -10%, var(--sh-accent-soft), transparent 60%); }
.panel { width: 100%; max-width: 480px; background: var(--sh-card); border: 1px solid var(--sh-border); border-radius: 20px; padding: 32px 28px; box-shadow: 0 20px 50px rgba(16, 24, 40, .08); }
.logo { width: 44px; height: 44px; display: grid; place-items: center; background: var(--sh-accent); color: #fff; border-radius: 12px; font-size: 22px; }
h2 { margin: 16px 0 4px; font-size: 22px; }
.muted { color: var(--sh-muted); font-size: 14px; line-height: 1.55; margin: 0 0 14px; }
.note { color: var(--sh-muted); font-size: 12.5px; line-height: 1.5; margin: 16px 0 6px; }
</style>
