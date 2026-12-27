<script setup lang="ts">
import { onMounted, onBeforeUnmount, ref, watch } from "vue";
import * as echarts from "echarts";
import { baseChart, dark } from "../theme";

const props = defineProps<{ option: any; height?: number }>();
const el = ref<HTMLDivElement>();
let chart: echarts.ECharts | null = null;
let ro: ResizeObserver | null = null;
const render = () => {
  const base = baseChart();
  // Merge the shared legend/tooltip styling into each chart's own instead of being replaced by it.
  chart?.setOption({
    ...base, ...props.option,
    legend: props.option.legend ? { ...base.legend, ...props.option.legend } : undefined,
    tooltip: { ...base.tooltip, ...props.option.tooltip },
  }, true);
};
onMounted(() => {
  chart = echarts.init(el.value!);
  render();
  ro = new ResizeObserver(() => chart?.resize());
  ro.observe(el.value!);
});
watch(() => props.option, render, { deep: true });
watch(dark, render);
onBeforeUnmount(() => { ro?.disconnect(); chart?.dispose(); });
</script>

<template><div ref="el" :style="{ height: (height ?? 280) + 'px', width: '100%' }" /></template>
