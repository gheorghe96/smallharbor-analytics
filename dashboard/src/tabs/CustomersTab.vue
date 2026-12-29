<script setup lang="ts">
import { ref, computed, onMounted } from "vue";
import { useRouter } from "vue-router";
import { ElMessage, ElMessageBox } from "element-plus";
import { supabase } from "../supabase";
import { rpc, fmtTime, rel, short, money } from "../api";

const props = defineProps<{ id: string; days: number }>();
const router = useRouter();

// ---- list / search ------------------------------------------------------------------------------
const q = ref("");
const rows = ref<any[]>([]);
const loading = ref(false);
async function search() {
  loading.value = true;
  rows.value = await rpc("analytics_customers", { p_app: props.id, p_q: q.value || null, p_limit: 100 });
  loading.value = false;
}
onMounted(async () => {
  creditsOn.value = !!(await supabase.from("analytics_apps").select("credits_enabled").eq("id", props.id).single()).data?.credits_enabled;
  await search();
});

const statusTag: Record<string, string> = { active: "success", trial: "warning", expired: "info", refunded: "danger" };
const fail = (e: any) => { ElMessage.error(e?.message ?? "Something went wrong"); return false; };
const when = (s?: string | null) => (s ? new Date(s).toLocaleDateString(undefined, { year: "numeric", month: "short", day: "numeric" }) : "never");

// ---- detail drawer ------------------------------------------------------------------------------
const open = ref(false);
const busy = ref(false);
const userId = ref("");
const ents = ref<Record<string, any>>({});
const subs = ref<any[]>([]);
const buys = ref<any[]>([]);
const accounts = ref<any[]>([]);
const grants = ref<any[]>([]);
const user = ref<any>(null);
const catalog = ref<any[]>([]);
const creditsOn = ref(false);
const wallet = ref<any>(null);

async function show(id: string) {
  userId.value = id; open.value = true; busy.value = true;
  wallet.value = null;
  const [e, s, p, a, g, u, c, w] = await Promise.all([
    supabase.rpc("analytics_customer_entitlements", { p_app: props.id, p_user: id }),
    supabase.from("analytics_subscriptions").select("*").eq("app_id", props.id).eq("user_id", id).order("started_at", { ascending: false }),
    supabase.from("analytics_purchases").select("*").eq("app_id", props.id).eq("user_id", id).order("created_at", { ascending: false }).limit(30),
    supabase.from("analytics_aliases").select("*").eq("app_id", props.id).eq("user_id", id),
    supabase.from("analytics_grants").select("*, analytics_entitlements(key)").eq("app_id", props.id).eq("user_id", id).order("created_at", { ascending: false }),
    supabase.from("analytics_users").select("*").eq("app_id", props.id).eq("user_id", id).maybeSingle(),
    supabase.from("analytics_entitlements").select("id,key,name").eq("app_id", props.id).order("created_at"),
    creditsOn.value ? supabase.rpc("analytics_customer_wallet", { p_app: props.id, p_user: id }) : Promise.resolve({ data: null }),
  ]);
  wallet.value = (w as any).data ?? null;
  ents.value = (e.data as any) ?? {};
  subs.value = s.data ?? []; buys.value = p.data ?? []; accounts.value = a.data ?? [];
  grants.value = g.data ?? []; user.value = u.data; catalog.value = c.data ?? [];
  busy.value = false;
}
const entList = computed(() => Object.entries(ents.value).map(([key, v]) => ({ key, ...(v as any) })));
async function reload() { await Promise.all([show(userId.value), search()]); }

// ---- manual grants ------------------------------------------------------------------------------
const DURATIONS = [
  { v: 7, l: "7 days" }, { v: 30, l: "30 days" }, { v: 90, l: "90 days" }, { v: 365, l: "1 year" }, { v: 0, l: "Until I remove it" },
];
const form = ref<{ entitlement_id: string; days: number; note: string }>({ entitlement_id: "", days: 30, note: "" });
async function addGrant() {
  if (!form.value.entitlement_id) return;
  const expires = form.value.days > 0 ? new Date(Date.now() + form.value.days * 86400_000).toISOString() : null;
  const { error } = await supabase.from("analytics_grants").insert({
    app_id: props.id, user_id: userId.value, entitlement_id: form.value.entitlement_id, expires_at: expires, note: form.value.note.trim() || null,
  });
  if (error) return fail(error);
  form.value.note = "";
  ElMessage.success("Granted. The app picks it up the next time it refreshes.");
  await reload();
}
async function removeGrant(g: any) {
  try {
    await ElMessageBox.confirm(`Remove this grant of “${g.analytics_entitlements?.key}”? The person loses that access unless a purchase also unlocks it.`, "Remove grant", { type: "warning", confirmButtonText: "Remove" });
  } catch { return; }
  const { error } = await supabase.from("analytics_grants").delete().eq("id", g.id);
  if (error) return fail(error);
  await reload();
}
const live = (g: any) => !g.expires_at || new Date(g.expires_at).getTime() > Date.now();
// ---- wallet -------------------------------------------------------------------------------------
const adj = ref<{ amount: number | null; note: string }>({ amount: null, note: "" });
const grantKind: Record<string, string> = { subscription: "subscription", pack: "extra", bonus: "bonus" };
const ledgerTag: Record<string, string> = { grant: "success", spend: "", refund: "warning", expire: "info", clawback: "danger", adjust: "info" };
async function adjust(sign: 1 | -1) {
  const n = Math.floor(Number(adj.value.amount));
  if (!n || n < 1) return;
  const { data, error } = await supabase.rpc("analytics_credits_adjust", { p_app: props.id, p_user: userId.value, p_amount: sign * n, p_note: adj.value.note.trim() || null });
  if (error) return fail(error);
  if ((data as any)?.ok === false) { ElMessage.error((data as any).error === "insufficient_credits" ? "They do not have that many credits" : String((data as any).error)); return; }
  adj.value = { amount: null, note: "" };
  ElMessage.success(sign > 0 ? "Credits added" : "Credits removed");
  await show(userId.value);
}
async function copy(t: string) { await navigator.clipboard.writeText(t); ElMessage.success("Copied"); }
</script>

<template>
  <el-card>
    <div class="bar">
      <el-input v-model="q" clearable placeholder="Search by user id, your account id, or a store transaction id" style="max-width: 520px" @keyup.enter="search" @clear="search">
        <template #append><el-button @click="search">Search</el-button></template>
      </el-input>
      <span class="muted">{{ rows.length }} customer{{ rows.length === 1 ? "" : "s" }}{{ q ? " matching" : "" }}</span>
    </div>
    <el-table v-loading="loading" :data="rows" size="small" style="cursor: pointer; margin-top: 12px" max-height="640" @row-click="(r: any) => show(r.user_id)">
      <el-table-column label="Customer" min-width="230">
        <template #default="{ row }"><code>{{ short(row.user_id) }}…</code><span v-if="row.accounts" class="muted"> · {{ row.accounts }}</span></template>
      </el-table-column>
      <el-table-column label="Plan" min-width="190">
        <template #default="{ row }">
          <span v-if="row.product_id">{{ row.product_id }} <el-tag :type="(statusTag[row.status] as any)" size="small">{{ row.status }}</el-tag></span>
          <span v-else class="muted">no store purchase</span>
        </template>
      </el-table-column>
      <el-table-column label="Ends" width="120"><template #default="{ row }">{{ row.product_id ? (row.expires_at ? when(row.expires_at) : "never") : "" }}</template></el-table-column>
      <el-table-column label="Grants" width="90"><template #default="{ row }"><el-tag v-if="row.grants > 0" type="warning" size="small">{{ row.grants }}</el-tag></template></el-table-column>
      <el-table-column label="Env" width="90"><template #default="{ row }"><el-tag v-if="row.environment" size="small" :type="row.environment === 'debug' ? 'info' : undefined">{{ row.environment }}</el-tag></template></el-table-column>
      <el-table-column label="Last seen" width="120"><template #default="{ row }">{{ row.last_seen ? rel(row.last_seen) : "–" }}</template></el-table-column>
    </el-table>
    <p class="muted hint">A customer is anyone with a store purchase, a linked account (<code>logIn</code>) or a manual grant. Anonymous visitors who never bought are under Users.</p>
  </el-card>

  <el-drawer v-model="open" :title="`Customer ${short(userId)}…`" size="640px">
    <div v-loading="busy">
      <div class="idrow">
        <code>{{ userId }}</code>
        <el-button size="small" @click="copy(userId)">Copy</el-button>
        <el-button size="small" @click="router.push(`/apps/${id}/users/${userId}`)">Events &amp; activity</el-button>
      </div>
      <div v-if="user" class="muted small">
        {{ user.platform }} {{ user.os_version }} · {{ user.device_model }} · {{ user.country || "–" }} · app {{ user.app_version || "–" }} · first seen {{ fmtTime(user.first_seen) }} · last seen {{ rel(user.last_seen) }}
      </div>

      <h4>Access right now</h4>
      <p class="muted small" style="margin-top: 0">What the app is told for this person, across all linked accounts.</p>
      <el-table v-if="entList.length" :data="entList" size="small">
        <el-table-column prop="key" label="Entitlement" min-width="130"><template #default="{ row }"><b>{{ row.key }}</b></template></el-table-column>
        <el-table-column label="From" min-width="170">
          <template #default="{ row }"><el-tag v-if="row.granted" type="warning" size="small">manual grant</el-tag><span v-else>{{ row.productId }}</span><el-tag v-if="row.isTrial" size="small" style="margin-left: 6px">trial</el-tag></template>
        </el-table-column>
        <el-table-column label="Ends" width="130"><template #default="{ row }">{{ row.expiresAt ? when(row.expiresAt) : "never" }}</template></el-table-column>
        <el-table-column label="Renews" width="80"><template #default="{ row }">{{ row.willRenew ? "yes" : "no" }}</template></el-table-column>
      </el-table>
      <el-empty v-else description="No active entitlements" :image-size="60" />

      <template v-if="creditsOn && wallet">
        <h4>Credits wallet</h4>
        <div class="wal">
          <div><span>Subscription</span><b>{{ wallet.balance.subscription }}</b></div>
          <div><span>Extra</span><b>{{ wallet.balance.extra }}</b></div>
          <div><span>Bonus</span><b>{{ wallet.balance.bonus }}</b></div>
          <div class="tot"><span>Total</span><b>{{ wallet.balance.total }}</b></div>
        </div>
        <p class="muted small">Wallet <code>{{ wallet.owner }}</code>{{ wallet.balance.nextExpiry ? ` · subscription credits last until ${when(wallet.balance.nextExpiry)}` : "" }}. Spent in this order: subscription, extra, bonus.</p>
        <div class="grant">
          <el-input-number v-model="adj.amount" :min="1" :max="1000000" :controls="false" placeholder="Credits" style="width: 120px" />
          <el-input v-model="adj.note" placeholder="Note (optional)" maxlength="160" style="width: 220px" />
          <el-button type="primary" :disabled="!adj.amount" @click="adjust(1)">Add credits</el-button>
          <el-button :disabled="!adj.amount" @click="adjust(-1)">Remove credits</el-button>
        </div>
        <el-table v-if="wallet.ledger.length" :data="wallet.ledger" size="small" style="margin-top: 12px" max-height="300">
          <el-table-column label="Time" width="170"><template #default="{ row }">{{ fmtTime(row.created_at) }}</template></el-table-column>
          <el-table-column label="Change" width="90"><template #default="{ row }"><b :style="{ color: row.delta > 0 ? '#16b394' : '#ef5b7b' }">{{ row.delta > 0 ? "+" : "" }}{{ row.delta }}</b></template></el-table-column>
          <el-table-column label="Kind" width="100"><template #default="{ row }"><el-tag :type="(ledgerTag[row.kind] as any)" size="small">{{ row.kind }}</el-tag></template></el-table-column>
          <el-table-column label="Detail" min-width="160" show-overflow-tooltip><template #default="{ row }">{{ row.note }}<span v-if="row.request_id" class="muted"> · {{ row.request_id }}</span></template></el-table-column>
        </el-table>
        <p v-else class="muted small">No credit activity yet.</p>
      </template>

      <h4>Manual grants</h4>
      <el-table v-if="grants.length" :data="grants" size="small">
        <el-table-column label="Entitlement" min-width="120"><template #default="{ row }">{{ row.analytics_entitlements?.key }}</template></el-table-column>
        <el-table-column label="Until" width="120"><template #default="{ row }"><span :class="{ muted: !live(row) }">{{ row.expires_at ? when(row.expires_at) : "removed by you" }}{{ !live(row) ? " (ended)" : "" }}</span></template></el-table-column>
        <el-table-column prop="note" label="Note" min-width="120" show-overflow-tooltip />
        <el-table-column width="90"><template #default="{ row }"><el-button size="small" text type="danger" @click="removeGrant(row)">Remove</el-button></template></el-table-column>
      </el-table>
      <div class="grant">
        <el-select v-model="form.entitlement_id" placeholder="Entitlement" style="width: 170px" :disabled="!catalog.length">
          <el-option v-for="c in catalog" :key="c.id" :value="c.id" :label="c.key" />
        </el-select>
        <el-select v-model="form.days" style="width: 170px"><el-option v-for="d in DURATIONS" :key="d.v" :value="d.v" :label="d.l" /></el-select>
        <el-input v-model="form.note" placeholder="Note (optional)" maxlength="200" style="width: 200px" />
        <el-button type="primary" :disabled="!form.entitlement_id" @click="addGrant">Grant access</el-button>
      </div>
      <p class="muted small">{{ catalog.length ? "A grant never shortens real access: if a purchase also unlocks the entitlement, the longer of the two applies. It does not charge anyone and does not count as revenue." : "Create an entitlement under Products & offerings first." }}</p>

      <h4>Linked accounts</h4>
      <div v-if="accounts.length" class="chips"><el-tag v-for="a in accounts" :key="a.account_id" size="small">{{ a.account_id }}</el-tag></div>
      <p v-else class="muted small">None. This is an anonymous device user; <code>Store.logIn(accountId)</code> links an account.</p>

      <h4>Subscriptions &amp; purchases</h4>
      <el-table v-if="subs.length" :data="subs" size="small">
        <el-table-column prop="product_id" label="Product" min-width="150" />
        <el-table-column label="Status" width="90"><template #default="{ row }"><el-tag :type="(statusTag[row.status] as any)" size="small">{{ row.status }}</el-tag></template></el-table-column>
        <el-table-column label="Started" width="110"><template #default="{ row }">{{ when(row.started_at) }}</template></el-table-column>
        <el-table-column label="Ends" width="110"><template #default="{ row }">{{ row.expires_at ? when(row.expires_at) : "never" }}</template></el-table-column>
        <el-table-column label="Renewals" width="85" prop="renewal_count" />
        <el-table-column label="Env" width="80"><template #default="{ row }"><el-tag size="small" :type="row.environment === 'debug' ? 'info' : undefined">{{ row.environment }}</el-tag></template></el-table-column>
        <el-table-column label="Store id" width="120"><template #default="{ row }"><code :title="row.original_transaction_id">{{ row.original_transaction_id.slice(0, 10) }}…</code></template></el-table-column>
      </el-table>
      <p v-else class="muted small">No store subscriptions or lifetime purchases for this user.</p>
      <el-table v-if="buys.length" :data="buys" size="small" style="margin-top: 12px" max-height="260">
        <el-table-column label="Time" width="170"><template #default="{ row }">{{ fmtTime(row.created_at) }}</template></el-table-column>
        <el-table-column prop="kind" label="Kind" width="100" />
        <el-table-column prop="product_id" label="Product" min-width="140" />
        <el-table-column label="Amount" width="100"><template #default="{ row }">{{ money(row.amount) }} {{ row.currency }}</template></el-table-column>
        <el-table-column label="Env" width="80"><template #default="{ row }"><el-tag size="small" :type="row.environment === 'debug' ? 'info' : undefined">{{ row.environment }}</el-tag></template></el-table-column>
      </el-table>
    </div>
  </el-drawer>
</template>

<style scoped>
.bar { display: flex; align-items: center; gap: 14px; flex-wrap: wrap; }
.muted { color: var(--sh-muted); }
.small { font-size: 12.5px; }
.hint { font-size: 12.5px; margin: 12px 0 0; line-height: 1.5; }
.idrow { display: flex; align-items: center; gap: 8px; flex-wrap: wrap; margin-bottom: 6px; }
h4 { margin: 22px 0 8px; }
.grant { display: flex; gap: 8px; flex-wrap: wrap; margin-top: 12px; }
.chips { display: flex; gap: 6px; flex-wrap: wrap; }
.wal { display: grid; grid-template-columns: repeat(4, 1fr); gap: 8px; }
.wal div { padding: 10px 12px; border-radius: 10px; background: var(--sh-hover); display: flex; flex-direction: column; gap: 2px; }
.wal span { font-size: 11.5px; color: var(--sh-muted); }
.wal b { font-size: 20px; }
.wal .tot { background: var(--sh-accent-soft); }
</style>
