import { createClient } from "@supabase/supabase-js";

export const SUPABASE_URL = import.meta.env.VITE_SUPABASE_URL as string;
export const supabase = createClient(SUPABASE_URL, import.meta.env.VITE_SUPABASE_ANON_KEY as string, {
  auth: { flowType: "pkce" }, // OAuth returns ?code=, not a #fragment (we use hash routing)
});
export const INGEST_URL = `${SUPABASE_URL}/functions/v1/ingest`;
