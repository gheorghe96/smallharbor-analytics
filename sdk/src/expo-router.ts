import { useEffect, useRef } from "react";
import { usePathname } from "expo-router";
import { screen } from "./core";

/** Call once in your root layout to track every expo-router navigation. */
export function useExpoRouterTracking(): void {
  const pathname = usePathname();
  const prev = useRef<string | null>(null);
  useEffect(() => {
    if (pathname && pathname !== prev.current) {
      prev.current = pathname;
      screen(pathname);
    }
  }, [pathname]);
}
