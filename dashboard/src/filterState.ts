import { ref, computed } from "vue";

/** The filter every report understands (see analytics_filtered_users in migration 0019). */
export type Filter = {
  platform?: string[]; country?: string[]; app_version?: string[]; os_version?: string[]; locale?: string[];
  paying?: boolean; has_account?: boolean; new_days?: number; props?: Record<string, string>;
};

/** The filter of the app being looked at. AppDetail loads it on entry and clears it on exit. */
export const filter = ref<Filter>({});

const clean = (f: Filter): Filter => {
  const o: Filter = {};
  for (const k of ["platform", "country", "app_version", "os_version", "locale"] as const) if (f[k]?.length) o[k] = f[k];
  if (typeof f.paying === "boolean") o.paying = f.paying;
  if (typeof f.has_account === "boolean") o.has_account = f.has_account;
  if (f.new_days) o.new_days = f.new_days;
  if (f.props && Object.keys(f.props).length) o.props = f.props;
  return o;
};
export const activeFilter = computed<Filter | null>(() => { const c = clean(filter.value); return Object.keys(c).length ? c : null; });
/** Changes whenever the effective filter changes: use as a component key to reload a tab. */
export const filterKey = computed(() => JSON.stringify(activeFilter.value));
export const filterCount = computed(() => {
  const c = activeFilter.value; if (!c) return 0;
  return Object.keys(c).length - (c.props ? 1 : 0) + Object.keys(c.props ?? {}).length;
});

const storeKey = (app: string) => `sh-filter-${app}`;
export function loadFilter(app: string) {
  try { filter.value = JSON.parse(localStorage.getItem(storeKey(app)) || "{}"); } catch { filter.value = {}; }
}
export function saveFilter(app: string) {
  const c = activeFilter.value;
  if (c) localStorage.setItem(storeKey(app), JSON.stringify(c)); else localStorage.removeItem(storeKey(app));
}
export const clearFilter = () => { filter.value = {}; };

/** Reports that take p_filter. */
export const FILTERABLE = new Set([
  "analytics_app_summary", "analytics_daily_stats", "analytics_top_events", "analytics_top_screens", "analytics_funnel", "analytics_funnel_ordered",
  "analytics_funnel_breakdown", "analytics_retention", "analytics_stickiness", "analytics_frequency", "analytics_event_trend", "analytics_event_props",
  "analytics_event_breakdown", "analytics_user_breakdown", "analytics_revenue_summary", "analytics_revenue_daily", "analytics_revenue_by",
  "analytics_subscriptions_summary", "analytics_subscriptions_list", "analytics_subscription_trend", "analytics_renewal_cohorts",
  "analytics_revenue_cohorts", "analytics_product_performance", "analytics_conversion_times", "analytics_paywall_exits", "analytics_paths",
]);
