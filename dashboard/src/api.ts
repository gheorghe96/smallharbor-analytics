import { supabase } from "./supabase";
import { activeFilter, FILTERABLE } from "./filterState";

/** Call a dashboard SQL function; returns rows ([] on error so a missing function never blanks the page). */
export async function rpc<T = any>(fn: string, args: Record<string, unknown>): Promise<T[]> {
  // the toolbar filter applies to every report that supports it, unless the caller passes its own
  if (FILTERABLE.has(fn) && activeFilter.value && args.p_filter === undefined) args = { ...args, p_filter: activeFilter.value };
  const { data, error } = await supabase.rpc(fn, args);
  if (error) console.error(fn, error.message);
  return (data as T[]) ?? [];
}

export const money = (n: unknown, digits = 2) =>
  "$" + Number(n ?? 0).toLocaleString(undefined, { minimumFractionDigits: 0, maximumFractionDigits: digits });
export const pct = (n: number, d: number) => (d > 0 ? Math.round((n / d) * 1000) / 10 : 0);

export const rel = (iso: string) => {
  const s = (Date.now() - new Date(iso).getTime()) / 1000;
  if (s < 90) return "just now";
  if (s < 5400) return Math.round(s / 60) + " min ago";
  if (s < 129600) return Math.round(s / 3600) + " h ago";
  return Math.round(s / 86400) + " d ago";
};
export const fmtTime = (s: string) => new Date(s).toLocaleString();
export const short = (id: string) => id.slice(0, 8);

export const PURCHASE_NAMES = ["purchase", "renewal", "trial_started", "refund", "cancel"];
export const kindTag: Record<string, string> = { purchase: "success", renewal: "success", trial_started: "warning", refund: "danger", cancel: "info" };

/** Sum of a numeric field over a slice of a daily series. */
export const sum = (rows: any[], key: string) => rows.reduce((a, r) => a + Number(r[key] ?? 0), 0);
/** Split a series fetched for 2×N days into [previous N, current N]. */
export const halves = <T>(rows: T[]): [T[], T[]] => { const h = Math.floor(rows.length / 2); return [rows.slice(0, h), rows.slice(h)]; };
/** Percent change from prev to cur; null when there is no baseline. */
export const change = (cur: number, prev: number): number | null => (prev > 0 ? Math.round(((cur - prev) / prev) * 1000) / 10 : null);
export const compact = (n: number) => new Intl.NumberFormat(undefined, { notation: "compact", maximumFractionDigits: 1 }).format(n);

/** Download rows as a CSV file (opens in Excel / Sheets). */
export function downloadCsv(name: string, rows: Record<string, unknown>[], columns?: string[]) {
  if (!rows.length) return;
  const cols = columns ?? Object.keys(rows[0]);
  const cell = (v: unknown) => {
    let t = v == null ? "" : typeof v === "object" ? JSON.stringify(v) : String(v);
    if (typeof v === "string" && /^[=+\-@]/.test(t)) t = "'" + t; // stops spreadsheets from running a value as a formula
    return /[",\n]/.test(t) ? '"' + t.replace(/"/g, '""') + '"' : t;
  };
  const csv = [cols.join(","), ...rows.map((r) => cols.map((c) => cell(r[c])).join(","))].join("\n");
  const a = document.createElement("a");
  a.href = URL.createObjectURL(new Blob(["\ufeff" + csv], { type: "text/csv;charset=utf-8" }));
  a.download = `${name}-${new Date().toISOString().slice(0, 10)}.csv`;
  a.click();
  setTimeout(() => URL.revokeObjectURL(a.href), 2000);
}

/** Seconds as "45s", "12 min", "3.2 h", "2.5 d". */
export function dur(s: unknown) {
  const n = Number(s);
  if (!isFinite(n) || s == null) return "–";
  if (n < 90) return Math.round(n) + "s";
  if (n < 5400) return Math.round(n / 60) + " min";
  if (n < 129600) return Math.round(n / 360) / 10 + " h";
  return Math.round(n / 8640) / 10 + " d";
}
