import { useEffect, useState } from "react";
import { screen } from "./core";
import { Store } from "./store";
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
