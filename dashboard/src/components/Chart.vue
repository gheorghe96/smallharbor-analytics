<script setup lang="ts">
import { onMounted, onBeforeUnmount, ref, watch } from "vue";
import * as echarts from "echarts";

const props = defineProps<{ option: any; height?: number }>();
const el = ref<HTMLDivElement>();
let chart: echarts.ECharts | null = null;
const resize = () => chart?.resize();
onMounted(() => {
  chart = echarts.init(el.value!);
  chart.setOption(props.option);
  window.addEventListener("resize", resize);
});
watch(() => props.option, (o) => chart?.setOption(o, true), { deep: true });
onBeforeUnmount(() => { window.removeEventListener("resize", resize); chart?.dispose(); });
</script>

<template><div ref="el" :style="{ height: (height ?? 280) + 'px', width: '100%' }" /></template>
