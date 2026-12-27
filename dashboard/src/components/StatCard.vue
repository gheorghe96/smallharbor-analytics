<script setup lang="ts">
import { ref, computed } from "vue";

/** Portfolio tile: big total, trend line and a per-app breakdown with share bars (collapsible past 3 apps). */
const props = defineProps<{
  title: string; icon: string; color: string; total: string;
  series?: number[]; rows: { name: string; hue: number; value: string; num: number }[];
}>();
const open = ref(false);
const sum = computed(() => props.rows.reduce((a, r) => a + r.num, 0));
const shown = computed(() => (open.value ? props.rows : props.rows.slice(0, 3)));
const share = (n: number) => (sum.value > 0 ? (n / sum.value) * 100 : 0);
const path = computed(() => {
  const d = props.series ?? [];
  if (d.length < 2) return "M0,34 L100,34";
  const max = Math.max(...d), min = Math.min(...d), span = max - min;
  if (span === 0) return `M0,34 L100,34`;
  return d.map((v, i) => `${i ? "L" : "M"}${(i / (d.length - 1)) * 100},${34 - ((v - min) / span) * 30}`).join(" ");
});
</script>

<template>
  <div class="stat">
    <div class="head">
      <span class="ico" :style="{ background: color + '26', color }"><svg width="16" height="16" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path :d="icon" /></svg></span>
      <span class="title">{{ title }}</span>
    </div>
    <div class="mid">
      <div class="total">{{ total }}</div>
      <svg class="line" viewBox="0 0 100 38" preserveAspectRatio="none">
        <path :d="path + ' L100,38 L0,38 Z'" :fill="color" opacity=".10" />
        <path :d="path" fill="none" :stroke="color" stroke-width="1.8" vector-effect="non-scaling-stroke" />
      </svg>
    </div>
    <div class="rows">
      <div v-for="r in shown" :key="r.name" class="r">
        <div class="r-top">
          <span class="av" :style="{ background: `hsl(${r.hue} 70% 55%)` }">{{ r.name.slice(0, 1).toUpperCase() }}</span>
          <span class="nm">{{ r.name }}</span>
          <b>{{ r.value }}</b><span class="pc">{{ share(r.num).toFixed(1) }}%</span>
        </div>
        <div class="bar"><div :style="{ width: share(r.num) + '%', background: color }" /></div>
      </div>
      <div v-if="!rows.length" class="muted" style="font-size: 13px">No apps yet</div>
    </div>
    <button v-if="rows.length > 3" class="more" @click="open = !open">{{ open ? "Show less" : `+${rows.length - 3} more apps` }} {{ open ? "▴" : "▾" }}</button>
  </div>
</template>

<style scoped>
.stat { background: var(--sh-card); border: 1px solid var(--sh-border); border-radius: 16px; padding: 16px 18px 12px; display: flex; flex-direction: column; }
.head { display: flex; align-items: center; gap: 10px; }
.ico { width: 28px; height: 28px; border-radius: 8px; display: grid; place-items: center; }
.title { font-weight: 600; font-size: 14px; }
.mid { display: flex; align-items: center; justify-content: space-between; gap: 12px; padding: 14px 0 12px; border-bottom: 1px solid var(--sh-border); }
.total { font-size: 34px; font-weight: 700; letter-spacing: -.03em; font-variant-numeric: tabular-nums; }
.line { width: 46%; height: 42px; }
.rows { padding-top: 12px; display: flex; flex-direction: column; gap: 10px; min-height: 120px; }
.r-top { display: flex; align-items: center; gap: 8px; font-size: 13px; }
.av { width: 20px; height: 20px; border-radius: 6px; display: grid; place-items: center; color: #fff; font-size: 11px; font-weight: 700; flex: none; }
.nm { flex: 1; min-width: 0; overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
.pc { width: 46px; text-align: right; color: var(--sh-muted); font-variant-numeric: tabular-nums; }
.bar { height: 4px; background: var(--sh-hover); border-radius: 99px; margin-top: 5px; overflow: hidden; }
.bar div { height: 100%; border-radius: 99px; min-width: 0; }
.more { background: none; border: none; color: var(--sh-accent); font: inherit; font-size: 13px; font-weight: 500; cursor: pointer; padding: 10px 0 2px; text-align: left; }
</style>
