<script setup lang="ts">
import { ref, computed, watch, onMounted } from "vue";
import { rpc, downloadCsv } from "../api";
import { env } from "../env";

const props = defineProps<{ id: string; days: number }>();
const steps = ref<string[]>(
  (localStorage.getItem("sh-funnel") || "first_open, onboarding_1, paywall_shown, purchase").split(",").map((s) => s.trim()).filter(Boolean));
const ordered = ref(true);
const windowHours = ref(168);
const funnel = ref<any[]>([]);
const options = ref<string[]>([]);
const loading = ref(false);
const dim = ref("");
const split = ref<any[]>([]);
async function loadSplit() {
  split.value = dim.value && ordered.value && steps.value.length >= 2
    ? await rpc("analytics_funnel_breakdown", { p_app: props.id, p_env: env.value, p_days: props.days, p_steps: steps.value, p_dim: dim.value, p_window_hours: windowHours.value })
    : [];
}
const groups = computed(() => {
  const by = new Map<string, any[]>();
  for (const r of split.value) { if (!by.has(r.label)) by.set(r.label, []); by.get(r.label)!.push(r); }
  return [...by.entries()].map(([label, rs]) => {
    rs.sort((a, b) => a.step - b.step);
    const f = Number(rs[0]?.users) || 0, l = Number(rs[rs.length - 1]?.users) || 0;
    return { label, steps: rs.map((r) => Number(r.users)), first: f, rate: f ? Math.round((l / f) * 1000) / 10 : 0 };
  }).sort((a, b) => b.first - a.first);
});
const exportCsv = () => downloadCsv("funnel", funnel.value.map((f) => ({ step: f.step, name: f.name, users: f.users })));

const presets = [
  { name: "Paywall → purchase", steps: ["paywall_shown", "paywall_plan_selected", "purchase_started", "purchase"] },
  { name: "Onboarding", steps: ["first_open", "onboarding_step_viewed", "paywall_shown"] },
  { name: "Install → paying", steps: ["first_open", "paywall_shown", "purchase"] },
];

async function loadOptions() {
  const a = { p_app: props.id, p_env: env.value, p_days: 90 };
  const [ev, sc] = await Promise.all([rpc("analytics_top_events", a), rpc("analytics_top_screens", a)]);
  options.value = [...new Set([...ev.map((e) => e.name), ...sc.map((s) => s.screen)])].filter(Boolean);
}
async function load() {
  localStorage.setItem("sh-funnel", steps.value.join(", "));
  if (steps.value.length < 2) { funnel.value = []; return; }
  loading.value = true;
  const a = { p_app: props.id, p_steps: steps.value, p_days: props.days, p_env: env.value };
  funnel.value = ordered.value ? await rpc("analytics_funnel_ordered", { ...a, p_window_hours: windowHours.value }) : await rpc("analytics_funnel", a);
  loading.value = false;
  await loadSplit();
}
onMounted(() => { loadOptions(); load(); });
watch([() => props.days, env, ordered, windowHours, steps], load, { deep: true });
watch(env, loadOptions);
watch(dim, loadSplit);

const first = computed(() => Number(funnel.value[0]?.users) || 0);
const rows = computed(() => funnel.value.map((f, i) => {
  const users = Number(f.users), before = i ? Number(funnel.value[i - 1].users) : users;
  return {
    name: f.name, users, i,
    width: first.value ? Math.max((users / first.value) * 100, users > 0 ? 2 : 0) : 0,
    fromFirst: first.value ? Math.round((users / first.value) * 1000) / 10 : 0,
    fromPrev: before ? Math.round((users / before) * 1000) / 10 : 0,
    lost: i ? before - users : 0,
  };
}));
const overall = computed(() => (rows.value.length && first.value ? rows.value[rows.value.length - 1].fromFirst : null));
const worst = computed(() => rows.value.slice(1).reduce((w: any, r) => (!w || r.fromPrev < w.fromPrev ? r : w), null as any));
const hues = ["#5b6cff", "#6f7dff", "#16b394", "#f5a524", "#ef5b7b", "#9b6bff"];
</script>

<template>
  <el-card style="margin-bottom: 16px">
    <div class="presets">
      <span class="muted small">Templates</span>
      <button v-for="p in presets" :key="p.name" class="chip" @click="steps = [...p.steps]">{{ p.name }}</button>
    </div>
    <div class="builder">
      <el-select v-model="steps" multiple filterable allow-create default-first-option collapse-tags-tooltip :max-collapse-tags="8"
        placeholder="Pick or type events/screens, in order" style="flex: 1; min-width: 300px">
        <el-option v-for="o in options" :key="o" :value="o" :label="o" />
      </el-select>
      <el-switch v-model="ordered" active-text="In order" inactive-text="Any order" />
      <el-select v-if="ordered" v-model="windowHours" style="width: 150px">
        <el-option :value="1" label="Within 1 hour" /><el-option :value="24" label="Within 1 day" /><el-option :value="168" label="Within 7 days" /><el-option :value="720" label="Within 30 days" />
      </el-select>
    </div>
  </el-card>

  <el-card v-loading="loading">
    <template #header>
      <div class="card-head">
        <span class="grow">Conversion funnel</span>
        <span v-if="overall != null" class="overall">{{ overall }}% overall conversion</span>
        <el-select v-model="dim" clearable placeholder="Split by…" size="small" style="width: 150px" :disabled="!ordered">
          <el-option value="platform" label="Platform" /><el-option value="country" label="Country" /><el-option value="app_version" label="App version" />
          <el-option value="os_version" label="OS version" /><el-option value="device_model" label="Device" /><el-option value="locale" label="Locale" />
          <el-option value="cohort_week" label="Install week" /><el-option value="paying" label="Paying / free" />
        </el-select>
        <el-button size="small" :disabled="!funnel.length" @click="exportCsv">Export CSV</el-button>
      </div>
    </template>
    <el-empty v-if="steps.length < 2" description="Add at least two steps" :image-size="64" />
    <div v-else class="steps">
      <div v-for="r in rows" :key="r.name + r.i" class="step">
        <div class="meta">
          <span class="idx">{{ r.i + 1 }}</span>
          <span class="nm">{{ r.name }}</span>
          <span class="us"><b>{{ r.users }}</b> users</span>
        </div>
        <div class="track"><div class="bar" :style="{ width: r.width + '%', background: hues[r.i % hues.length] }" /></div>
        <div class="foot">
          <span>{{ r.fromFirst }}% of first step</span>
          <span v-if="r.i" :class="{ bad: r.fromPrev < 40 }">{{ r.fromPrev }}% from previous · <b>{{ r.lost }}</b> dropped</span>
        </div>
      </div>
    </div>
    <div v-if="worst && worst.lost > 0" class="insight">
      <b>Biggest drop:</b> {{ worst.fromPrev }}% continue from the previous step to <code>{{ worst.name }}</code>, {{ worst.lost }} users leave there.
    </div>
    <el-table v-if="groups.length" :data="groups" size="small" style="margin-top: 20px">
      <el-table-column prop="label" :label="dim" min-width="120" />
      <el-table-column v-for="(st, i) in steps" :key="st" :label="st" min-width="100"><template #default="{ row }">{{ row.steps[i] ?? 0 }}</template></el-table-column>
      <el-table-column label="First → last" width="110"><template #default="{ row }"><b>{{ row.rate }}%</b></template></el-table-column>
    </el-table>
    <p class="hint">Steps can be event or screen names. “In order” counts a user at step N only if they did every earlier step first, within the chosen time of step 1.</p>
  </el-card>
</template>

<style scoped>
.small { font-size: 12px; }
.presets { display: flex; align-items: center; gap: 8px; flex-wrap: wrap; margin-bottom: 12px; }
.chip { border: 1px solid var(--sh-border); background: var(--sh-card); color: var(--sh-text); border-radius: 999px; padding: 4px 12px; font: inherit; font-size: 12.5px; cursor: pointer; }
.chip:hover { border-color: var(--sh-accent); color: var(--sh-accent); }
.builder { display: flex; gap: 12px; flex-wrap: wrap; align-items: center; }
.overall { font-size: 13px; font-weight: 600; color: #0f9f7e; background: rgba(22, 179, 148, .12); padding: 3px 10px; border-radius: 999px; }
.steps { display: flex; flex-direction: column; gap: 18px; }
.meta { display: flex; align-items: center; gap: 10px; margin-bottom: 6px; font-size: 14px; }
.idx { width: 22px; height: 22px; border-radius: 7px; background: var(--sh-hover); display: grid; place-items: center; font-size: 12px; font-weight: 600; color: var(--sh-muted); }
.nm { font-weight: 600; flex: 1; min-width: 0; overflow: hidden; text-overflow: ellipsis; }
.us { color: var(--sh-muted); font-variant-numeric: tabular-nums; }
.us b { color: var(--sh-text); font-size: 16px; }
.track { height: 34px; background: var(--sh-hover); border-radius: 9px; overflow: hidden; }
.bar { height: 100%; border-radius: 9px; transition: width .5s cubic-bezier(.2, .8, .2, 1); }
.foot { display: flex; justify-content: space-between; gap: 12px; font-size: 12px; color: var(--sh-muted); margin-top: 5px; }
.foot .bad { color: #e0436a; }
.insight { margin-top: 20px; padding: 12px 14px; border-radius: 10px; background: var(--sh-accent-soft); font-size: 13px; }
</style>
