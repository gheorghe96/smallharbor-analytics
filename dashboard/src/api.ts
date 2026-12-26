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
