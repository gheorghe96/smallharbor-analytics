# Smallharbor, hosted and free for other developers: plan

Status: **superseded 2026-12-29.** The owner chose bring-your-own-Supabase (no hosting cost beyond the domain), implemented as `@smallharbor/cli` plus a dashboard that connects to any project at runtime. This document is kept as the audit and as the plan if a hosted service is ever revisited.
Goal: a developer signs up at smallharbor.app, adds an app, adds products, installs the SDK from npm / SPM / Maven, and gets analytics,
subscriptions and entitlements, free, with no Supabase, PostHog or RevenueCat account of their own.

## 1. Audit of today's system (read-only, 2026-12-29)

### What is already sound
- **Row level security is on for every `analytics_*` table**, and every table that holds app data has an owner policy:
  `owner_id = auth.uid() AND analytics_is_admin()` (directly on `analytics_apps`, through the app for the rest). `analytics_admins`
  and `analytics_migrations` have RLS and no policies, so nobody reads them through the API.
- **All 22 dashboard RPCs are `security invoker`**, so they run under the caller's RLS. Passing someone else's `p_app` returns nothing.
  Only two `security definer` functions are callable by users: `analytics_is_admin()` and `analytics_customer_entitlements()`, and
  the second checks admin + app ownership itself.
- **Every write path is service-role only** (`ingest_batch`, `record_purchase`, `apply_subscription`, `bind_subscription`,
  `set_subscription_state`, `log_notification`, `link_account`, `entitlements_for`). They are reachable only through the edge functions.
- **Trust comes from the store, not from the client.** The app key is public by design and can only write events and read an
  app's public catalog. Purchases are accepted only with an Apple-signed JWS (verified against Apple Root G3, bundle id checked) or a
  Google purchase token verified with the Play Developer API.
- Notification rejections are throttled (50 per hour per app) so a public key cannot fill the log.

### Gaps that block a public launch
| # | Gap | Why it matters | Phase |
|---|-----|----------------|-------|
| G1 | **Access is an allow-list** (`analytics_admins`, managed by SQL) | No self-serve signup; every policy depends on this one function | P1 |
| G2 | **The Supabase project is shared** with another app (its auth users, its auth settings, which we must not touch) | Public signups would create users in the other app's auth, and quotas/backups/cost are shared | P0 |
| G3 | **No volume limits on ingest.** Caps are per request only (100 events, 256 KB). The app key is visible in every shipped app | Anyone can flood any app's events, or burn the database; no per-app or per-account quota, no kill switch, no key rotation | P2 |
| G4 | **No rate limiting on the `sdk` function** (offerings, entitlements, validate, login) | `validate` calls Apple/Google; `login` writes aliases | P2 |
| G5 | **One global Google service account and one global Play push token** | Other developers' Play apps need their own access grant and their own push token | P4 |
| G6 | **Events are kept forever**; only notifications are pruned (90 days). 749 events = 624 kB today | Storage grows without bound; the free tier of any host fills up | P3 |
| G7 | **No tenant limits:** apps per account, events per month, products per app | One account can use everything | P1/P2 |
| G8 | **No data-rights tooling:** delete an app's end-user data, export, delete an account | Required for GDPR-style requests; developers are the controllers, we are the processor | P3 |
| G9 | **No legal pages** (terms, privacy policy, data processing terms, sub-processor list) | Cannot take other people's end-user data without them | P5 |
| G10 | **Edge functions use the service role and scope by app key**, so isolation there depends on code review, not RLS | One missed `app_id` filter is a cross-tenant leak. Needs a deliberate per-function review and automated cross-tenant tests | P1 |
| G11 | **No operations:** alerts, cost cap, status page, backups tested, support address, abuse handling | Needed before strangers depend on it | P6 |

### Known limits to state publicly (from the purchases design)
Account ids passed to `logIn` are the developer's trust boundary; no grace period or account hold; no consumables; Android regular offer only;
the entitlement cache is not in the Keychain; a Play license-tester purchase made from a sideloaded build works but is `debug`.

## 2. Phases

**P0. Decisions and a clean home (before any code)**
- Create a **new, dedicated Supabase project** for the hosted service (own auth, own limits). The current shared project keeps serving
  Pagefold and Memories until they are migrated (optional, last).
- Decide limits and pricing: free forever or free during a beta; events per month, apps per account, retention.
- Done when: the decisions in section 3 are answered and the project exists.

**P1. Tenants and isolation**
- Replace `analytics_admins` with real accounts: `analytics_accounts` (user, plan, limits, created), `analytics_is_admin()` becomes
  "has an active account". Sign-in: GitHub (exists) plus email link. One migration; every existing policy keeps working.
- Enforce limits in the database: apps per account, products per app, grants per app.
- Deep review of each edge function for `app_id` scoping, then an **automated cross-tenant test suite**: two accounts, every table,
  every RPC and every edge-function route, asserting account B never sees or changes account A's data. Runs in CI.
- Done when: the suite passes and a fresh signup can create an app with no manual SQL.

**P2. Abuse protection and quotas**
- Per-app and per-account **monthly event quota** with a counter, a soft warning and a hard stop (events dropped, SDK told `429` so it backs off).
- Rate limits on `ingest` and `sdk` per app key and per IP (Cloudflare in front of the functions, or a counter table).
- **Rotate app key** and **pause app** in the dashboard; optional allowed-bundle-id check on ingest.
- Done when: a load script that floods one app cannot slow another app or exceed the account's quota.

**P3. Retention and data rights**
- Prune raw events after N days (proposal: 90) after rolling up daily aggregates, so charts keep their history.
- Dashboard actions: delete an end user's data, delete an app (exists), export an app's data, delete the account.
- Done when: storage per app is bounded and a deletion request can be fulfilled from the dashboard.

**P4. Self-serve onboarding**
- Signup, first-run wizard on top of the existing **Setup checklist**, and a hosted default endpoint in the SDKs so a developer only needs the app key.
- **Google Play:** each developer invites *our* service account into their Play Console (like RevenueCat) and creates a Pub/Sub push
  subscription with a **per-app push token** (replacing the single global token). Docs for each step.
- npm README, Swift Package and Maven coordinates, a "Hello purchases" tutorial per platform.
- Done when: someone who has never seen the project integrates analytics and a sandbox purchase in under an hour, unassisted.

**P5. Legal and trust** (needs you, and ideally a lawyer's review)
- Terms of Service, Privacy Policy, a data processing addendum (developers are controllers of their end users' data), sub-processor list
  (hosting provider, Cloudflare), security page, contact and abuse address, cookie-free dashboard statement.
- Done when: signup requires accepting the terms and every legal page is live and linked.

**P6. Operations and launch**
- Monitoring and alerts (error rate, ingest lag, quota near limits, cost), tested backup restore, status page, support inbox, incident runbook.
- **Private beta** with 5 to 10 developers for 2 to 4 weeks, fix what they hit, then public launch.

## 3. Decisions needed from you
1. **New Supabase project and cost.** A dedicated project that stays up for ingest needs a paid plan (check current pricing and the free
   tier's inactivity pausing). OK to create one, and which region (EU or US)?
2. **Free policy.** Free forever with limits, or free beta first? Suggested starting limits: 3 apps per account, 100k events per month per
   account, 90 days raw retention. Change freely.
3. **Sign-in:** GitHub only, or GitHub plus email link?
4. **Who is the legal entity** and the contact address for the terms, privacy policy and abuse reports? I will draft the pages; you review and publish.
5. **Source:** keep the repository private (npm package stays public and MIT), or open the SDKs?
6. **Name and domain:** stay on smallharbor.app.
7. **Pagefold and Memories:** stay on the current project (recommended until the hosted one is proven) or migrate later.

## 4. Suggested order
P0 decisions, then P1 (tenants, isolation tests), P2 (quotas, rate limits), P3 (retention), P4 (onboarding), with P5 (legal) written
in parallel as soon as decision 4 is answered, then P6 and the beta. P1 and P2 are the launch blockers on the technical side.
