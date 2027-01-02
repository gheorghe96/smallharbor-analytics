import { useCallback, useEffect, useRef, useState } from "react";
import { screen } from "./core";
import { Store, buildSubscriptions } from "./store";
import type { Offering, Outcome, Plan, Subscriptions } from "./store";
import type { Credits } from "./store";

/** Hook: fires a screen view when the component mounts. */
export function useTrackScreen(name: string, props?: Record<string, string | number | boolean | null>): void {
  useEffect(() => { screen(name, props); }, [name]); // eslint-disable-line react-hooks/exhaustive-deps
}

/** Component form: <TrackScreen name="onboarding_1" /> */
export function TrackScreen({ name }: { name: string }): null {
  useTrackScreen(name);
  return null;
}

/** Hook: is this entitlement active right now? Updates on purchases, renewals and expiry. Works offline. */
export function useEntitlement(key: string): boolean {
  const [on, setOn] = useState(() => Store.isEntitled(key));
  useEffect(() => Store.subscribe(() => setOn(Store.isEntitled(key))), [key]);
  return on;
}

/** Hook: the user's credit wallet (null until fetched, or when the app has no credits). Fetches once, then follows purchases. */
export function useCredits(): Credits | null {
  const [c, setC] = useState<Credits | null>(() => Store.cachedCredits());
  useEffect(() => {
    const off = Store.subscribeCredits(setC);
    Store.credits().catch(() => {});
    return off;
  }, []);
  return c;
}

export interface UseSubscriptions extends Subscriptions {
  /** True until the first load finishes. */
  loading: boolean;
  /** Why the last load failed (offline with nothing cached, no expo-iap ...), or null. */
  error: Error | null;
  /** Loads the offering again. Runs by itself at mount and whenever the store reconnects. */
  reload: () => Promise<void>;
  /** Buys a plan. Resolves with the outcome; plans and `current` update by themselves after a success. */
  purchase: (plan: Plan) => Promise<Outcome>;
  /** Restores what the user bought before (new phone, reinstall). */
  restore: () => Promise<void>;
  /** True while a purchase or a restore is running: disable your buttons. */
  busy: boolean;
}

/**
 * Hook: the paywall data, already processed. Starts the store, loads the current offering with live prices and
 * follows purchases, renewals and expiry. `plans` carries price per month, savings and what the user owns.
 */
export function useSubscriptions(): UseSubscriptions {
  const [subs, setSubs] = useState<Subscriptions>(() => buildSubscriptions(null, Store.entitlements()));
  const [loading, setLoading] = useState(true);
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState<Error | null>(null);
  const offeringRef = useRef<Offering | null>(null);
  const alive = useRef(true);

  const rebuild = useCallback(() => {
    if (alive.current) setSubs(buildSubscriptions(offeringRef.current, Store.entitlements()));
  }, []);

  const reload = useCallback(async () => {
    try {
      const o = await Store.offerings();
      offeringRef.current = o;
      if (!alive.current) return;
      setError(null);
      rebuild();
    } catch (e) {
      if (alive.current) setError(e instanceof Error ? e : new Error(String(e)));
    } finally {
      if (alive.current) setLoading(false);
    }
  }, [rebuild]);

  useEffect(() => {
    alive.current = true;
    void reload();
    const offEnt = Store.subscribe(rebuild);
    const offReady = Store.onReady(() => { void reload(); });
    return () => { alive.current = false; offEnt(); offReady(); };
  }, [reload, rebuild]);

  const purchase = useCallback(async (plan: Plan) => {
    setBusy(true);
    try { return await Store.purchase(plan.package); }
    finally { if (alive.current) { setBusy(false); rebuild(); } }
  }, [rebuild]);

  const restore = useCallback(async () => {
    setBusy(true);
    try { await Store.restore(); }
    finally { if (alive.current) { setBusy(false); rebuild(); } }
  }, [rebuild]);

  return { ...subs, loading, error, reload, purchase, restore, busy };
}
