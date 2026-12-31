<script setup lang="ts">
import { ref, watch, onMounted, onBeforeUnmount, type Component } from "vue";
import { useRouter } from "vue-router";
import { supabase } from "../supabase";
import { deleteApp } from "../deleteApp";
import SetupGuide from "../components/SetupGuide.vue";
import OverviewTab from "../tabs/OverviewTab.vue";
import RevenueTab from "../tabs/RevenueTab.vue";
import SubscriptionsTab from "../tabs/SubscriptionsTab.vue";
import NotificationsTab from "../tabs/NotificationsTab.vue";
import RetentionTab from "../tabs/RetentionTab.vue";
import EventsTab from "../tabs/EventsTab.vue";
import FunnelTab from "../tabs/FunnelTab.vue";
import UsersTab from "../tabs/UsersTab.vue";
import LiveTab from "../tabs/LiveTab.vue";
import ProductsTab from "../tabs/ProductsTab.vue";
import ChecklistTab from "../tabs/ChecklistTab.vue";
import CustomersTab from "../tabs/CustomersTab.vue";
import CreditsTab from "../tabs/CreditsTab.vue";
import ConversionTab from "../tabs/ConversionTab.vue";
import AlertsTab from "../tabs/AlertsTab.vue";
import DataTab from "../tabs/DataTab.vue";
import FilterBar from "../components/FilterBar.vue";
import { filterKey, loadFilter, clearFilter } from "../filterState";
import { env } from "../env";

const props = defineProps<{ id: string }>();
const router = useRouter();
const app = ref<any>(null);
const days = ref(Number(localStorage.getItem("sh-days")) || 30);
const tab = ref(localStorage.getItem("sh-tab") || "overview");
const collapsed = ref(localStorage.getItem("sh-side") === "1");
watch(collapsed, (c) => localStorage.setItem("sh-side", c ? "1" : "0"));

type Item = { key: string; label: string; icon: string; comp?: Component; range?: boolean; filters?: boolean };
const groups: { title: string; items: Item[] }[] = [
  { title: "Product analytics", items: [
    { key: "overview", label: "Overview", icon: "M3 13h8V3H3v10zm0 8h8v-6H3v6zm10 0h8V11h-8v10zm0-18v6h8V3h-8z", comp: OverviewTab, range: true, filters: true },
    { key: "events", label: "Events & screens", icon: "M13 2L3 14h7l-1 8 10-12h-7l1-8z", comp: EventsTab, range: true, filters: true },
    { key: "funnel", label: "Funnels", icon: "M3 4h18l-7 8v6l-4 2v-8L3 4z", comp: FunnelTab, range: true, filters: true },
    { key: "conversion", label: "Conversion", icon: "M3 17l6-6 4 4 8-8M15 7h6v6", comp: ConversionTab, range: true, filters: true },
    { key: "retention", label: "Retention", icon: "M3 3v18h18M7 14l4-4 3 3 5-6", comp: RetentionTab, range: true, filters: true },
    { key: "users", label: "Users", icon: "M16 11a4 4 0 1 0-8 0 4 4 0 0 0 8 0zM4 21c0-4 4-6 8-6s8 2 8 6", comp: UsersTab },
    { key: "live", label: "Live events", icon: "M12 12m-2 0a2 2 0 1 0 4 0 2 2 0 1 0-4 0M5 12a7 7 0 0 1 14 0M2 12a10 10 0 0 1 20 0", comp: LiveTab },
  ] },
  { title: "Revenue", items: [
    { key: "revenue", label: "Revenue", icon: "M12 2v20M17 6H9.5a3.5 3.5 0 0 0 0 7h5a3.5 3.5 0 0 1 0 7H6", comp: RevenueTab, range: true, filters: true },
    { key: "subscriptions", label: "Subscriptions", icon: "M21 12a9 9 0 1 1-3-6.7M21 3v6h-6", comp: SubscriptionsTab, range: true, filters: true },
    { key: "customers", label: "Customers", icon: "M17 21v-2a4 4 0 0 0-4-4H5a4 4 0 0 0-4 4v2M9 11a4 4 0 1 0 0-8 4 4 0 0 0 0 8zM23 21v-2a4 4 0 0 0-3-3.9M16 3.1a4 4 0 0 1 0 7.8", comp: CustomersTab },
    { key: "credits", label: "Credits", icon: "M12 2a10 10 0 1 0 0 20 10 10 0 0 0 0-20zM9 9.5c0-1 1.3-1.8 3-1.8s3 .8 3 1.8-1.3 1.7-3 2.3-3 1.3-3 2.4 1.3 1.8 3 1.8 3-.8 3-1.8M12 6v1.7M12 16.3V18", comp: CreditsTab, range: true },
    { key: "products", label: "Products & offerings", icon: "M20 7l-8-4-8 4m16 0l-8 4m8-4v10l-8 4m0-10L4 7m8 4v10M4 7v10l8 4", comp: ProductsTab },
    { key: "notifications", label: "Store notifications", icon: "M18 8a6 6 0 0 0-12 0c0 7-3 9-3 9h18s-3-2-3-9M13.7 21a2 2 0 0 1-3.4 0", comp: NotificationsTab, range: true },
  ] },
  { title: "Project", items: [
    { key: "alerts", label: "Alerts", icon: "M18 8a6 6 0 0 0-12 0c0 7-3 9-3 9h18s-3-2-3-9M13.7 21a2 2 0 0 1-3.4 0M12 3v2", comp: AlertsTab },
    { key: "data", label: "Data health & sharing", icon: "M4 6c0-1.7 3.6-3 8-3s8 1.3 8 3-3.6 3-8 3-8-1.3-8-3zM4 6v6c0 1.7 3.6 3 8 3s8-1.3 8-3V6M4 12v6c0 1.7 3.6 3 8 3s8-1.3 8-3v-6", comp: DataTab },
    { key: "checklist", label: "Setup checklist", icon: "M9 11l3 3L22 4M21 12v7a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2V5a2 2 0 0 1 2-2h11", comp: ChecklistTab },
    { key: "setup", label: "Setup", icon: "M12 15a3 3 0 1 0 0-6 3 3 0 0 0 0 6zM19.4 15a1.7 1.7 0 0 0 .3 1.8l.1.1a2 2 0 1 1-2.8 2.8l-.1-.1a1.7 1.7 0 0 0-1.8-.3 1.7 1.7 0 0 0-1 1.5V21a2 2 0 1 1-4 0v-.1a1.7 1.7 0 0 0-1.1-1.5 1.7 1.7 0 0 0-1.8.3l-.1.1a2 2 0 1 1-2.8-2.8l.1-.1a1.7 1.7 0 0 0 .3-1.8 1.7 1.7 0 0 0-1.5-1H3a2 2 0 1 1 0-4h.1a1.7 1.7 0 0 0 1.5-1.1 1.7 1.7 0 0 0-.3-1.8l-.1-.1a2 2 0 1 1 2.8-2.8l.1.1a1.7 1.7 0 0 0 1.8.3H9a1.7 1.7 0 0 0 1-1.5V3a2 2 0 1 1 4 0v.1a1.7 1.7 0 0 0 1 1.5 1.7 1.7 0 0 0 1.8-.3l.1-.1a2 2 0 1 1 2.8 2.8l-.1.1a1.7 1.7 0 0 0-.3 1.8V9a1.7 1.7 0 0 0 1.5 1H21a2 2 0 1 1 0 4h-.1a1.7 1.7 0 0 0-1.5 1z" },
  ] },
];
const all = groups.flatMap((g) => g.items);
const current = () => all.find((i) => i.key === tab.value) ?? all[0];

loadFilter(props.id);
onBeforeUnmount(clearFilter);
onMounted(async () => {
  app.value = (await supabase.from("analytics_apps").select("*").eq("id", props.id).single()).data;
});
watch(tab, (t) => localStorage.setItem("sh-tab", t));
watch(days, (d) => localStorage.setItem("sh-days", String(d)));

async function remove() {
  if (await deleteApp(app.value)) router.push("/");
}
</script>

<template>
  <div v-if="app" class="shell" :class="{ collapsed }">
    <aside class="side">
      <button class="back" :title="collapsed ? 'All apps' : ''" @click="router.push('/')">
        <svg width="16" height="16" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="M19 12H5M12 19l-7-7 7-7" /></svg>
        <span class="lbl">All apps</span>
      </button>
      <div class="app-id" :title="collapsed ? app.name : ''">
        <div class="avatar">{{ app.name.slice(0, 1).toUpperCase() }}</div>
        <div class="lbl"><b>{{ app.name }}</b><div class="muted small">{{ env === "debug" ? "Debug data" : "Production data" }}</div></div>
      </div>
      <nav>
        <template v-for="g in groups" :key="g.title">
          <div class="group"><span class="lbl">{{ g.title }}</span></div>
          <a v-for="i in g.items" :key="i.key" :class="{ on: tab === i.key }" :title="collapsed ? i.label : ''" @click="tab = i.key">
            <svg width="18" height="18" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round"><path :d="i.icon" /></svg>
            <span class="lbl">{{ i.label }}</span>
          </a>
        </template>
      </nav>
      <button class="toggle" :title="collapsed ? 'Expand sidebar' : 'Collapse sidebar'" @click="collapsed = !collapsed">
        <svg width="16" height="16" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" :style="{ transform: collapsed ? 'rotate(180deg)' : 'none' }"><path d="M11 17l-5-5 5-5M18 17l-5-5 5-5" /></svg>
        <span class="lbl">Collapse</span>
      </button>
    </aside>

    <section class="content">
      <div class="toolbar">
        <div class="page-title" style="margin: 0"><h3>{{ current().label }}</h3></div>
        <div class="spacer" />
        <el-tag v-if="env === 'debug'" type="warning" effect="dark" round>Debug data</el-tag>
        <el-radio-group v-model="env">
          <el-radio-button value="release">Release</el-radio-button>
          <el-radio-button value="debug">Debug</el-radio-button>
        </el-radio-group>
        <el-select v-if="current().range" v-model="days" style="width: 140px">
          <el-option :value="7" label="Last 7 days" /><el-option :value="14" label="Last 14 days" /><el-option :value="30" label="Last 30 days" /><el-option :value="90" label="Last 90 days" /><el-option :value="180" label="Last 180 days" /><el-option :value="365" label="Last 365 days" />
        </el-select>
      </div>

      <FilterBar v-if="current().filters" :app="id" />
      <template v-if="tab === 'setup'">
        <el-card>
          <SetupGuide :app-key="app.app_key" />
          <el-divider />
          <el-button type="danger" plain @click="remove">Delete app…</el-button>
        </el-card>
      </template>
      <component :is="current().comp" v-else :id="id" :days="days" :key="tab + filterKey" @goto="(t: string) => (tab = t)" />
    </section>
  </div>
</template>

<style scoped>
.shell { --w: 244px; padding-left: var(--w); transition: padding-left .2s ease; }
.shell.collapsed { --w: 68px; }
.side { position: fixed; top: 56px; left: 0; bottom: 0; width: var(--w); z-index: 10; box-sizing: border-box; padding: 14px 12px; display: flex; flex-direction: column;
  background: var(--sh-card); border-right: 1px solid var(--sh-border); overflow-y: auto; overflow-x: hidden; transition: width .2s ease; }
.back { display: flex; align-items: center; gap: 10px; background: none; border: none; color: var(--sh-muted); font: inherit; font-size: 13px; cursor: pointer; padding: 6px 10px; margin-bottom: 10px; border-radius: 9px; text-align: left; }
.back:hover { color: var(--sh-text); background: var(--sh-hover); }
.app-id { display: flex; align-items: center; gap: 10px; margin-bottom: 8px; padding: 8px 10px; border-radius: 12px; background: var(--sh-hover); white-space: nowrap; }
.avatar { width: 32px; height: 32px; flex: none; border-radius: 10px; background: var(--sh-accent); color: #fff; display: grid; place-items: center; font-weight: 700; }
.small { font-size: 11.5px; }
nav { flex: 1; }
nav a { display: flex; align-items: center; gap: 12px; padding: 9px 10px; border-radius: 9px; color: var(--sh-muted); font-size: 13.5px; font-weight: 500; cursor: pointer; user-select: none; white-space: nowrap; }
nav a svg, .back svg, .toggle svg { flex: none; }
nav a:hover { background: var(--sh-hover); color: var(--sh-text); }
nav a.on { background: var(--sh-accent-soft); color: var(--sh-accent); }
.group { font-size: 11px; text-transform: uppercase; letter-spacing: .07em; color: var(--sh-muted); margin: 16px 10px 6px; font-weight: 600; opacity: .8; white-space: nowrap; height: 14px; }
.toggle { display: flex; align-items: center; gap: 12px; background: none; border: none; color: var(--sh-muted); font: inherit; font-size: 13px; cursor: pointer; padding: 9px 10px; border-radius: 9px; margin-top: 8px; border-top: 1px solid var(--sh-border); border-radius: 0 0 9px 9px; }
.toggle:hover { color: var(--sh-text); background: var(--sh-hover); }
.toolbar { display: flex; align-items: center; gap: 12px; margin-bottom: 18px; flex-wrap: wrap; }
.content { min-width: 0; max-width: 1360px; margin: 0 auto; }

/* collapsed: icons only; labels hidden, group titles become hairlines */
.collapsed .lbl { display: none; }
.collapsed .group { height: 0; margin: 12px 8px; border-top: 1px solid var(--sh-border); }
.collapsed nav a, .collapsed .back, .collapsed .toggle { justify-content: center; padding-left: 0; padding-right: 0; }
.collapsed .app-id { justify-content: center; padding: 8px 0; background: none; }

@media (max-width: 900px) {
  .shell, .shell.collapsed { padding-left: 0; }
  .side { position: static; width: auto; padding: 0 0 4px; background: none; border: none; overflow: visible; }
  .app-id, .group, .back, .toggle { display: none; }
  nav { display: flex; gap: 4px; overflow-x: auto; }
  nav a { white-space: nowrap; }
  .collapsed .lbl { display: inline; }
  .collapsed nav a { justify-content: flex-start; padding: 9px 10px; }
}
</style>
