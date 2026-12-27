<script setup lang="ts">
import { computed } from "vue";

/**
 * Metric tile: label, big value, change vs the previous period and an optional sparkline.
 * `delta` is a percentage (or null when there is nothing to compare); `badUp` flips the colour for metrics where up is bad (refunds).
 */
const props = defineProps<{
  label: string; value: string | number; delta?: number | null; badUp?: boolean;
  spark?: number[]; sub?: string; accent?: string;
}>();

const dir = computed(() => (props.delta == null || props.delta === 0 ? "flat" : props.delta > 0 ? "up" : "down"));
const good = computed(() => (dir.value === "flat" ? null : (dir.value === "up") !== !!props.badUp));
const path = computed(() => {
  const d = props.spark ?? [];
  if (d.length < 2) return "";
  const max = Math.max(...d), min = Math.min(...d), span = max - min || 1;
  const w = 100, h = 28;
  return d.map((v, i) => `${i ? "L" : "M"}${(i / (d.length - 1)) * w},${h - 2 - ((v - min) / span) * (h - 4)}`).join(" ");
});
const area = computed(() => (path.value ? `${path.value} L100,28 L0,28 Z` : ""));
</script>

<template>
  <div class="kpi-card">
    <div class="top">
      <span class="label">{{ label }}</span>
      <span v-if="delta != null" class="delta" :class="{ pos: good === true, neg: good === false }">
        <svg v-if="dir !== 'flat'" width="10" height="10" viewBox="0 0 10 10"><path :d="dir === 'up' ? 'M5 1 L9 7 H1 Z' : 'M5 9 L9 3 H1 Z'" fill="currentColor" /></svg>
        {{ Math.abs(delta) }}%
      </span>
    </div>
    <div class="value">{{ value }}</div>
    <div v-if="sub" class="sub">{{ sub }}</div>
    <svg v-if="path" class="spark" viewBox="0 0 100 28" preserveAspectRatio="none">
      <path :d="area" :fill="accent ?? 'var(--sh-accent)'" opacity=".12" />
      <path :d="path" fill="none" :stroke="accent ?? 'var(--sh-accent)'" stroke-width="1.6" vector-effect="non-scaling-stroke" />
    </svg>
  </div>
</template>

<style scoped>
.kpi-card { position: relative; background: var(--sh-card); border: 1px solid var(--sh-border); border-radius: 14px; padding: 14px 16px 12px; overflow: hidden; display: flex; flex-direction: column; min-height: 104px; }
.top { display: flex; align-items: center; justify-content: space-between; gap: 8px; }
.label { font-size: 12.5px; color: var(--sh-muted); font-weight: 500; }
.value { font-size: 26px; font-weight: 650; letter-spacing: -.02em; color: var(--sh-text); margin-top: 6px; font-variant-numeric: tabular-nums; }
.sub { font-size: 11.5px; color: var(--sh-muted); margin-top: 2px; }
.delta { display: inline-flex; align-items: center; gap: 3px; font-size: 11.5px; font-weight: 600; color: var(--sh-muted); background: var(--sh-hover); padding: 2px 7px; border-radius: 999px; }
.delta.pos { color: #0f9f7e; background: rgba(22, 179, 148, .12); }
.delta.neg { color: #e0436a; background: rgba(239, 91, 123, .12); }
.spark { position: absolute; left: 0; right: 0; bottom: 0; width: 100%; height: 28px; opacity: .9; }
</style>
