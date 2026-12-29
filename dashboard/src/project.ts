// Which Supabase project this dashboard talks to. Every developer runs their own project, so the connection is a
// runtime choice kept in this browser (localStorage); a build-time VITE_ pair is only a default for the author's own deploy.
export interface Project { url: string; anonKey: string }
const KEY = "sh-project";

export function normalizeUrl(u: string): string {
  let s = u.trim().replace(/\/+$/, "");
  if (s && !/^https?:\/\//i.test(s)) s = "https://" + s;
  return s;
}

export function getProject(): Project | null {
  try {
    const raw = localStorage.getItem(KEY);
    if (raw) {
      const p = JSON.parse(raw);
      if (p?.url && p?.anonKey) return { url: normalizeUrl(p.url), anonKey: String(p.anonKey) };
    }
  } catch { /* fall through */ }
  const url = import.meta.env.VITE_SUPABASE_URL as string | undefined;
  const anonKey = import.meta.env.VITE_SUPABASE_ANON_KEY as string | undefined;
  return url && anonKey ? { url: normalizeUrl(url), anonKey } : null;
}

export function saveProject(p: Project) { localStorage.setItem(KEY, JSON.stringify({ url: normalizeUrl(p.url), anonKey: p.anonKey.trim() })); }
export function clearProject() { localStorage.removeItem(KEY); }

/** Checks that the URL is a Supabase project and the key belongs to it; returns whether GitHub sign-in is enabled. */
export async function probeProject(p: Project): Promise<{ ok: true; github: boolean } | { ok: false; error: string }> {
  try {
    const r = await fetch(`${normalizeUrl(p.url)}/auth/v1/settings`, { headers: { apikey: p.anonKey.trim() } });
    if (r.status === 401 || r.status === 403) return { ok: false, error: "The project answered, but this key was rejected. Use the anon / publishable key." };
    if (!r.ok) return { ok: false, error: `The project answered with HTTP ${r.status}. Check the URL.` };
    const s = await r.json();
    return { ok: true, github: !!s?.external?.github };
  } catch {
    return { ok: false, error: "Could not reach that URL. It should look like https://abcdefgh.supabase.co" };
  }
}
