import { createClient } from "@supabase/supabase-js";
import { getProject } from "./project";

// Not connected yet: a placeholder client that is never used (the router sends everyone to /connect first).
const project = getProject();
export const CONNECTED = !!project;
export const SUPABASE_URL = project?.url ?? "";
export const supabase = createClient(project?.url ?? "https://not-connected.invalid", project?.anonKey ?? "not-connected", {
  auth: { flowType: "pkce" }, // OAuth returns ?code=, not a #fragment (we use hash routing)
});
export const INGEST_URL = `${SUPABASE_URL}/functions/v1/ingest`;
