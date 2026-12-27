import { supabase } from "./supabase";

/** Call a dashboard SQL function; returns rows ([] on error so a missing function never blanks the page). */
export async function rpc<T = any>(fn: string, args: Record<string, unknown>): Promise<T[]> {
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
