# Smallharbor Analytics

First-party analytics for React Native / Expo apps.

- `sdk/` — `@smallharbor/analytics` (npm). Anonymous user ID, sessions, screens, custom events, offline queue.
- `supabase/` — Postgres schema + RLS + `ingest` Edge Function.
- `dashboard/` — Vue 3 + Element Plus, served at https://smallharbor.app/dashboard.

## One-time setup

1. Create a Supabase project (free tier is fine to start; Pro $25/mo before real traffic).
2. Add your dashboard user (Authentication → Users → Add user, auto-confirm), then make it an admin:
   `insert into analytics_admins select id from auth.users where email = 'you@example.com';`
   Auth settings are left untouched, so the project can be shared with another app.
3. Link and deploy the backend:
   ```bash
   cd supabase && supabase link --project-ref <ref>
   supabase db push
   supabase functions deploy ingest --no-verify-jwt
   ```
4. Dashboard:
   ```bash
   cd dashboard && cp .env.example .env   # fill URL + anon key
   npm run dev                            # http://localhost:5173/dashboard/
   npm run deploy:site                    # builds into ../smallharbor-site/dashboard
   ```
   Then deploy `smallharbor-site` as usual (wrangler deploy).
5. SDK: `cd sdk && npm test`, then `npm login` and `npm publish --access public` (needs the `@smallharbor` npm org).

## Using it
Dashboard → New app → copy the generated snippet (contains the app key and endpoint) into the app.

## Notes
- The app key is public (ships in the app bundle); it can only write events. Reads require your login (RLS).
- Raw events can be pruned with `select analytics_prune_events(180)` (schedule via pg_cron).
- Privacy: the SDK sends a random device-generated UUID, no ads ID, no IP stored (country from the edge header only). Mention analytics in your privacy policy; `optOut()` / `reset()` are provided.
