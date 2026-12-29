# Smallharbor Wallet: design (draft v1)

Status: backend built and tested 2026-12-29 (migration 0017, `sdk` routes, `supabase/tests/wallet_scenarios.sql`); not yet applied to production. Dashboard and SDKs are next. Decisions in section 10.
Motivating app: Pixby (generates images and videos; each request costs credits).

Goal: a developer defines credit products in the dashboard; users get credits from subscriptions
(per period) and from one-time packs (extra); the developer's backend spends credits per request and
can ask "can this user afford X?". All of it is verified against the store and recorded in a ledger.

## 1. Concepts

| Concept | Meaning | Example |
|---|---|---|
| Wallet | One per user (or per account after `logIn`) holding credit grants | user 7f3… |
| Subscription credits | Granted on every paid period of a subscription; they expire when the subscription expires | weekly $10 → 100 credits |
| Extra credits | Bought as consumable packs, never expire | 500 credits for $4.99 |
| Bonus credits | Manual or promo grants from the dashboard | support gift, 20 credits |
| Spend | Removes credits for one request, idempotent by `requestId` | image = 5, video = 15 |
| Ledger | Append-only history of every change | grant, spend, refund, expire, clawback |

Spend order: **subscription credits first, then extra, then bonus.** Subscription credits are used first because they
can expire; extra credits (paid separately, never expire) come next; bonus credits (gifts) last.

## 2. Who is allowed to spend (the important decision)

The app key is public (it ships inside the app). If only the app can call `spend`, a modified client can
skip the call and still use the generation service, so **the developer's own backend must enforce it**:

```
app (user)  ──generate request──▶  Pixby backend  ──spend(user, 5, requestId)──▶  Smallharbor
                                         │  ok → run the generation
                                         │  insufficient_credits → return 402 to the app
                                         └─ generation failed → refund(requestId)
```

- Server calls use a new **server key** per app (`shs_…`, secret, created in the dashboard, rotatable,
  never shipped in an app). It authorises `spend`, `refund`, `check`, `balance`, `grant`.
- The client may read its own balance with the public app key (display only): `Store.credits()`.
- Client-only spending (no backend) is possible for apps whose costs are local, but it can be bypassed. It is
  offered with that warning, off by default.

## 3. Data model (migration 0017, `analytics_*` only)

```
analytics_products           + kind 'consumable'   + credits int           -- pack size, or credits per period for subscriptions
                             + credit_expiry 'period'|'rollover'|'never'   -- subscription products only
analytics_wallets            (app_id, owner, updated_at)                   -- lock row, owner = account id after logIn, else user id
analytics_credit_grants      (id, app_id, owner, kind 'subscription'|'pack'|'bonus', amount, remaining,
                              expires_at, source_ref, environment, created_at,
                              unique (app_id, source_ref))                 -- source_ref = store transaction id: idempotent
analytics_credit_ledger      (id, app_id, owner, delta, kind 'grant'|'spend'|'refund'|'expire'|'clawback'|'adjust',
                              grant_id, request_id, note, created_at,
                              unique (app_id, owner, request_id) where kind = 'spend')
analytics_server_keys        (app_id, key_hash, created_at, revoked_at)    -- store only a hash, show the key once
```

Balance = sum of `remaining` over grants with `expires_at is null or expires_at > now()`, split by kind.
`spend` runs in one transaction: lock the wallet row, check the balance, take credits from grants in the
order above, write ledger rows. Two concurrent spends cannot double-spend because of the lock.
`requestId` makes retries safe: the same id returns the original result without charging twice.

## 4. Granting credits (backend)

- **Subscription:** every renewal is a new store transaction id (already de-duplicated). On a new paid
  period, grant `credits` with `expires_at` = period end (`period`), or with no expiry capped at N periods
  (`rollover`). Replays and old events grant nothing because `source_ref` is unique.
- **Pack (consumable):** validate the signed transaction (Apple) or purchase token (Google) exactly as
  purchases are validated today, grant once by transaction id.
- **Refund:** Apple REFUND / Play voided purchase → claw back what is left of that grant. Credits already
  spent cannot be recovered; the shortfall is recorded in the ledger (`clawback`, shown in the dashboard)
  and the balance never goes below zero unless the decision below says otherwise.
- **Cancel / expire:** unspent subscription credits expire with the period; extra credits stay.
- **Manual:** dashboard "Add credits / Remove credits" (support gifts, corrections), always in the ledger.

## 5. API

Server (header `Authorization: Bearer shs_…`, JSON over HTTPS, `POST …/functions/v1/sdk/<route>`; a wallet is named by `accountId`, or by `userId` = the app user id):

| Route | Body | Result |
|---|---|---|
| `credits-check` | `{ userId \| accountId, cost }` | `{ ok, balance, shortBy }` (no change) |
| `credits-spend` | `{ userId, cost, requestId, reason? }` | `{ ok: true, balance }` or `402 { error: "insufficient_credits", balance, shortBy }` |
| `credits-refund` | `{ userId, requestId }` | gives back what that spend took, once |
| `credits-balance` | `{ userId }` | `{ subscription, extra, bonus, total, nextExpiry }` |
| `credits-grant` | `{ userId, amount, note }` | bonus credits |

Client (public app key, read only, route `credits`): `Store.credits()` returns `{ subscription, extra, bonus, total, nextExpiry }`,
cached for offline display, refreshed after a purchase and on foreground. `Store.canAfford(cost)` answers
from that balance for UI (disable the Generate button); the server's `spend` is the real check.
Packs use the existing `Store.purchase(package)`; the SDK finishes (Apple) or consumes (Google) the
transaction **after** the server confirms the grant, so a failed grant never loses a purchase.

## 6. Dashboard

- Products: add pack products and "credits per period" with the expiry mode on subscription products.
- Customers: wallet card (balance by kind, next expiry), full ledger, add / remove credits.
- Revenue and Insights: credits granted vs spent per day, spend per reason (image vs video), top spenders,
  users who ran out of credits, revenue per credit.
- Setup: create and rotate the server key; copy-paste examples for Node, Deno, Python and curl.

## 7. Identity and environment

- Credits follow the owner: before `logIn` the wallet belongs to the anonymous user id; `logIn` merges it
  into the account wallet (and later devices see the same balance). Apps without `logIn` get per-device wallets,
  which are lost with the device. Documented loudly; accounts are recommended for anything that costs money.
- Like entitlements, credits ignore environment so sandbox purchases are testable; ledger rows keep the
  environment, and dashboard revenue keeps Debug and Release apart.

## 8. Risks and limits

- Consumables are the most error-prone store flow: Google refunds an unconsumed purchase after 3 days, Apple
  can re-deliver unfinished transactions. Needs careful handling and real sandbox tests that only you can do.
- A hacked client cannot mint credits (grants come only from store-verified transactions) but can spend its own
  balance freely if the developer enforces spending client-side. Hence the server key.
- Fraud and refund abuse: a user can spend credits and then refund the purchase. The clawback records the loss;
  repeated refunders can be flagged in the dashboard (later).
- No fractional credits (integers), no currency conversion, no gifting between users, no auto top-up.
- Price per credit and pack sizes live in the store consoles and the dashboard, not in code.

## 9. Build plan

1. **Backend:** migration 0017 (tables, grant/spend/refund/expire functions, `consumable` kind), `sdk` routes, server keys,
   daily expiry job, Deno tests for idempotency, concurrency, ordering, refund, clawback and expiry.
2. **Dashboard:** product credits config, server keys, Customers wallet and ledger, credit charts, docs.
3. **SDKs:** `credits()`, `canAfford()`, consumable purchase and finish/consume in JS/Expo, Swift and Kotlin,
   plus unit tests and docs with a server-side example.
4. **Device tests (you):** one subscription period grant, one pack purchase, one refund, on iOS and Android sandbox.
5. **Pixby integration:** only if you want it; separate change in that app.

## 10. Decisions (made)

1. Spending is enforced by the developer's backend with a server key; the app can only read its balance. Client-only spending stays optional and off by default.
2. Subscription credits expire when the subscription expires. While it is active, unused credits stay and new periods add more (so they accumulate across renewals; an optional cap per product can limit that).
3. Spend order: subscription, then extra, then bonus.
4. The wallet belongs to the user (the app user id; after `logIn` it is the account's, so it survives reinstalls). Wallets are never shared between users.
5. All three SDKs (JS/Expo, Swift, Kotlin).
6. Refunded credits already spent: the balance floors at zero and the shortfall is logged.
7. **The wallet is optional per app.** An app can use subscriptions only, subscriptions plus credits, or credits only:
   - A per-app switch "Credits" in the dashboard turns the wallet on; when off, the credit routes answer `credits_disabled` and the UI is hidden.
   - Subscription products have an optional "credits per period" (empty = no credits).
   - Credit packs are consumable products with no entitlement, so an app with only packs never needs a subscription or `isEntitled`.
   - `isEntitled` keeps working unchanged for apps that do not use credits.
