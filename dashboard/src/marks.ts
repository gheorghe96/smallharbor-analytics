import { ref } from "vue";
import { supabase } from "./supabase";

export type Mark = { day: string; label: string; kind: string };
export const marks = ref<Mark[]>([]);

/** Notes the owner wrote plus every app version's first day, for drawing on charts. */
export async function loadMarks(app: string, env: string) {
  const [n, v] = await Promise.all([
    supabase.from("analytics_annotations").select("day,label,kind").eq("app_id", app).order("day"),
    supabase.rpc("analytics_version_releases", { p_app: app, p_env: env }),
  ]);
  const notes: Mark[] = (n.data ?? []).map((r: any) => ({ day: r.day, label: r.label, kind: r.kind }));
  const versions: Mark[] = ((v.data as any[]) ?? []).map((r) => ({ day: r.day, label: "v" + r.app_version, kind: "version" }));
  marks.value = [...notes, ...versions].sort((a, b) => a.day.localeCompare(b.day));
}

/** An ECharts markLine for the marks whose day is on the chart's x axis ("MM-DD" labels). */
export function markLine(labels: string[]) {
  const byDay = new Map<string, string[]>();
  for (const m of marks.value) {
    const k = m.day.slice(5);
    if (!labels.includes(k)) continue;
    byDay.set(k, [...(byDay.get(k) ?? []), m.label]);
  }
  if (!byDay.size) return undefined;
  return {
    symbol: "none", silent: false, animation: false,
    lineStyle: { type: "dashed", color: "#8a94a6", width: 1 },
    label: { show: false },
    tooltip: { formatter: (p: any) => `${p.data.name}<br/>${(byDay.get(p.data.name) ?? []).join("<br/>")}` },
    data: [...byDay.keys()].map((k) => ({ xAxis: k, name: k })),
  };
}
