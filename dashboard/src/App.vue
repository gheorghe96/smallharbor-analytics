<script setup lang="ts">
import { ref, onMounted } from "vue";
import { useRouter } from "vue-router";
import { supabase } from "./supabase";
import { dark, toggleTheme } from "./theme";

const router = useRouter();
const email = ref<string | null>(null);
onMounted(async () => {
  email.value = (await supabase.auth.getSession()).data.session?.user.email ?? null;
  supabase.auth.onAuthStateChange((_e, s) => { email.value = s?.user.email ?? null; });
});
async function signOut() { await supabase.auth.signOut(); router.push("/login"); }
</script>

<template>
  <header v-if="email" class="topbar">
    <router-link to="/" class="brand">
      <span class="logo">⚓</span><span>Smallharbor</span><span class="light">Analytics</span>
    </router-link>
    <span class="spacer" />
    <router-link to="/docs" class="navlink">Docs</router-link>
    <button class="icon-btn" :title="dark ? 'Light mode' : 'Dark mode'" @click="toggleTheme">
      <svg v-if="dark" width="16" height="16" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round"><circle cx="12" cy="12" r="4"/><path d="M12 2v2M12 20v2M4.9 4.9l1.4 1.4M17.7 17.7l1.4 1.4M2 12h2M20 12h2M4.9 19.1l1.4-1.4M17.7 6.3l1.4-1.4"/></svg>
      <svg v-else width="16" height="16" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="M21 12.8A9 9 0 1 1 11.2 3a7 7 0 0 0 9.8 9.8z"/></svg>
    </button>
    <span class="who">{{ email }}</span>
    <el-button size="small" @click="signOut">Sign out</el-button>
  </header>
  <main class="main"><router-view /></main>
</template>

<style>
.topbar { position: sticky; top: 0; z-index: 20; display: flex; align-items: center; gap: 12px; height: 56px; padding: 0 24px; background: color-mix(in srgb, var(--sh-card) 88%, transparent); backdrop-filter: blur(10px); border-bottom: 1px solid var(--sh-border); }
.brand { display: flex; align-items: center; gap: 8px; font-weight: 650; color: var(--sh-text); text-decoration: none; letter-spacing: -.01em; }
.brand .logo { width: 28px; height: 28px; display: grid; place-items: center; background: var(--sh-accent); color: #fff; border-radius: 8px; font-size: 15px; }
.brand .light { color: var(--sh-muted); font-weight: 500; }
.spacer { flex: 1; }
.navlink { color: var(--sh-muted); text-decoration: none; font-size: 13.5px; font-weight: 500; padding: 6px 10px; border-radius: 8px; }
.navlink:hover, .navlink.router-link-active { color: var(--sh-text); background: var(--sh-hover); }
.who { color: var(--sh-muted); font-size: 13px; }
@media (max-width: 640px) { .who, .brand .light { display: none; } .topbar { padding: 0 14px; } }
.icon-btn { display: grid; place-items: center; width: 32px; height: 32px; border-radius: 10px; border: 1px solid var(--sh-border); background: var(--sh-card); color: var(--sh-muted); cursor: pointer; }
.icon-btn:hover { color: var(--sh-text); background: var(--sh-hover); }
.main { padding: 24px; min-height: calc(100vh - 56px); box-sizing: border-box; }
@media (max-width: 640px) { .main { padding: 14px; } }
</style>
