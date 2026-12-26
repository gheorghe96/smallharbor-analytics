<script setup lang="ts">
import { ref, computed, watch, onMounted } from "vue";
import Chart from "../components/Chart.vue";
import { rpc } from "../api";
import { env } from "../env";

const props = defineProps<{ id: string; days: number }>();
const stepsText = ref(localStorage.getItem("sh-funnel") || "first_open, onboarding_1, paywall_shown, purchase");
const ordered = ref(true);
const windowHours = ref(168);
const funnel = ref<any[]>([]);

async function load() {
  localStorage.setItem("sh-funnel", stepsText.value);
  const steps = stepsText.value.split(",").map((s) => s.trim()).filter(Boolean);
  if (!steps.length) { funnel.value = []; return; }
  funnel.value = ordered.value
    ? await rpc("analytics_funnel_ordered", { p_app: props.id, p_steps: steps, p_days: props.days, p_env: env.value, p_window_hours: windowHours.value })
    : await rpc("analytics_funnel", { p_app: props.id, p_steps: steps, p_days: props.days, p_env: env.value });
}
onMounted(load);
watch([() => props.days, env, ordered, windowHours], load);

const option = computed(() => ({
  tooltip: {}, grid: { left: 10, right: 40, top: 10, bottom: 20, containLabel: true },
  xAxis: { type: "value" },
  yAxis: { type: "category", inverse: true, data: funnel.value.map((f) => f.name) },
  series: [{ type: "bar", data: funnel.value.map((f) => f.users), label: { show: true, position: "right" } }],
}));
const first = computed(() => Number(funnel.value[0]?.users) || 0);
const stepPct = (i: number) => (i === 0 ? "100%" : Number(funnel.value[i - 1].users) ? Math.round((funnel.value[i].users / funnel.value[i - 1].users) * 100) + "%" : "–");
const totalPct = (i: number) => first.value ? Math.round((funnel.value[i].users / first.value) * 100) + "%" : "–";
</script>

<template>
  <el-card>
    <div style="display: flex; gap: 8px; margin-bottom: 12px; flex-wrap: wrap; align-items: center">
      <el-input v-model="stepsText" placeholder="comma separated screens/events, in order" style="flex: 1; min-width: 280px" @keyup.enter="load" />
      <el-switch v-model="ordered" active-text="In order" inactive-text="Any order" />
      <el-select v-if="ordered" v-model="windowHours" style="width: 170px">
        <el-option :value="1" label="Within 1 hour" /><el-option :value="24" label="Within 1 day" /><el-option :value="168" label="Within 7 days" /><el-option :value="720" label="Within 30 days" />
      </el-select>
      <el-button type="primary" @click="load">Update</el-button>
    </div>
    <Chart :option="option" :height="Math.max(160, funnel.length * 48)" />
    <el-table :data="funnel" size="small" style="margin-top: 8px">
      <el-table-column prop="step" label="#" width="50" /><el-table-column prop="name" label="Step" />
      <el-table-column prop="users" label="Users" width="90" />
      <el-table-column label="From previous" width="130"><template #default="{ $index }">{{ stepPct($index) }}</template></el-table-column>
      <el-table-column label="From first" width="110"><template #default="{ $index }">{{ totalPct($index) }}</template></el-table-column>
    </el-table>
    <p class="hint">Steps can be event names or screen names. “In order” counts a user at step N only if they did every earlier step first, within the chosen time of step 1.</p>
  </el-card>
</template>
