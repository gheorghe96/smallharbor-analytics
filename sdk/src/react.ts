import { useEffect } from "react";
import { screen } from "./core";

/** Hook: fires a screen view when the component mounts. */
export function useTrackScreen(name: string, props?: Record<string, string | number | boolean | null>): void {
  useEffect(() => { screen(name, props); }, [name]); // eslint-disable-line react-hooks/exhaustive-deps
}

/** Component form: <TrackScreen name="onboarding_1" /> */
export function TrackScreen({ name }: { name: string }): null {
  useTrackScreen(name);
  return null;
}
