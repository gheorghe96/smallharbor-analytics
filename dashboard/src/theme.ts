import { ref, watch } from "vue";

/** Light / dark theme, remembered; defaults to the OS setting. */
const saved = localStorage.getItem("sh-theme");
export const dark = ref(saved ? saved === "dark" : window.matchMedia?.("(prefers-color-scheme: dark)").matches);
function apply() { document.documentElement.classList.toggle("dark", dark.value); }
apply();
watch(dark, (v) => { localStorage.setItem("sh-theme", v ? "dark" : "light"); apply(); });
export const toggleTheme = () => { dark.value = !dark.value; };

export const PALETTE = ["#5b6cff", "#16b394", "#f5a524", "#ef5b7b", "#9b6bff", "#2bb3e8", "#8a94a6"];

const c = () => dark.value
  ? { text: "#9aa3b5", line: "#262c3a", tipBg: "#1a1f2b", tipText: "#e7eaf1" }
  : { text: "#6b7385", line: "#eceff5", tipBg: "#ffffff", tipText: "#1a2233" };

/** Options every chart shares: palette, quiet axes, rounded tooltip. */
export function baseChart() {
  const t = c();
  return {
    color: PALETTE,
    backgroundColor: "transparent",
    textStyle: { fontFamily: "Inter, -apple-system, system-ui, sans-serif", color: t.text },
    tooltip: {
      backgroundColor: t.tipBg, borderColor: t.line, borderWidth: 1, padding: [8, 12],
      textStyle: { color: t.tipText, fontSize: 12 }, extraCssText: "border-radius:10px;box-shadow:0 8px 24px rgba(0,0,0,.12)",
    },
    legend: { textStyle: { color: t.text }, icon: "circle", itemWidth: 8, itemHeight: 8, top: 0 },
  };
}
export const xAxis = (data: string[]) => ({
  type: "category" as const, data, boundaryGap: true,
  axisLine: { lineStyle: { color: c().line } }, axisTick: { show: false },
  axisLabel: { color: c().text, fontSize: 11, hideOverlap: true },
});
export const yAxis = (extra: Record<string, unknown> = {}) => ({
  type: "value" as const, minInterval: 1,
  axisLine: { show: false }, axisTick: { show: false },
  axisLabel: { color: c().text, fontSize: 11 },
  splitLine: { lineStyle: { color: c().line, type: "dashed" as const } },
  ...extra,
});
export const gradient = (hex: string, top = 0.28) => ({
  type: "linear", x: 0, y: 0, x2: 0, y2: 1,
  colorStops: [{ offset: 0, color: hex + Math.round(top * 255).toString(16).padStart(2, "0") }, { offset: 1, color: hex + "00" }],
});
