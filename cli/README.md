# @smallharbor/cli

Install and update Smallharbor (product analytics, subscriptions and entitlements) in **your own Supabase project**. Your data stays in your account; there is no hosted service and nothing to pay us.

```bash
supabase login
npx @smallharbor/cli init --project-ref YOUR_PROJECT_REF --email you@example.com
npx @smallharbor/cli dashboard
```

| Command | What it does |
|---|---|
| `init` | Applies the migrations, deploys the 5 edge functions, creates your admin user, sets the Google Play notification token |
| `update` | Applies new migrations and redeploys the functions (safe to repeat) |
| `status` | Shows applied migrations and which functions answer |
| `play --service-account key.json` | Stores the Google Play validation key as a project secret |
| `dashboard` | Serves the dashboard on `http://localhost:4173/dashboard/` (loopback only) |

The project ref is the 20 letters at the start of your project URL (`abcdefghijklmnopqrst.supabase.co`), also shown in Supabase → Project Settings → General → Reference ID.

Requirements: Node 18+, the Supabase CLI (or `npx` fetches it), and a Supabase project you own. Free plan projects pause after a week of inactivity; use a paid plan for a live app.

Set `SMALLHARBOR_ADMIN_PASSWORD` to avoid the interactive password prompt (CI). Passwords and keys are never written to disk by the CLI.
