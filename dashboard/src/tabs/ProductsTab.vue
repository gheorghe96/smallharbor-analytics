<script setup lang="ts">
import { ref, computed, onMounted } from "vue";
import { ElMessage, ElMessageBox } from "element-plus";
import { supabase } from "../supabase";

const props = defineProps<{ id: string; days: number }>();
const emit = defineEmits<{ (e: "goto", tab: string): void }>();
const creditsOn = ref(false);

const loading = ref(true);
const bundle = ref("");
const pkgName = ref("");
const savedIds = ref({ bundle: "", pkg: "" });
const ents = ref<any[]>([]);
const prods = ref<any[]>([]);
const offs = ref<any[]>([]);

const KINDS = [
  { v: "weekly", l: "Weekly" }, { v: "monthly", l: "Monthly" }, { v: "two_month", l: "2 months" }, { v: "three_month", l: "3 months" },
  { v: "six_month", l: "6 months" }, { v: "annual", l: "Annual" }, { v: "lifetime", l: "Lifetime" }, { v: "custom", l: "Custom" },
];

const fail = (e: any) => { ElMessage.error(e?.message ?? "Something went wrong"); return false; };

async function load() {
  const [a, e, p, o] = await Promise.all([
    supabase.from("analytics_apps").select("id,bundle_id,package_name,credits_enabled").eq("id", props.id).single(),
    supabase.from("analytics_entitlements").select("*").eq("app_id", props.id).order("created_at"),
    supabase.from("analytics_products").select("*, analytics_product_entitlements(entitlement_id)").eq("app_id", props.id).order("created_at"),
    supabase.from("analytics_offerings").select("*, analytics_packages(*)").eq("app_id", props.id).order("created_at"),
  ]);
  creditsOn.value = !!a.data?.credits_enabled;
  bundle.value = a.data?.bundle_id ?? ""; pkgName.value = a.data?.package_name ?? "";
  savedIds.value = { bundle: bundle.value, pkg: pkgName.value };
  ents.value = e.data ?? [];
  prods.value = (p.data ?? []).map((r: any) => ({ ...r, entitlement_ids: (r.analytics_product_entitlements ?? []).map((x: any) => x.entitlement_id) }));
  offs.value = (o.data ?? []).map((r: any) => ({ ...r, packages: [...(r.analytics_packages ?? [])].sort((x: any, y: any) => x.position - y.position) }));
  loading.value = false;
}
onMounted(load);

// ---- readiness ---------------------------------------------------------------------------------
const steps = computed(() => [
  { ok: !!bundle.value, text: "Bundle id set (required to validate App Store purchases)" },
  { ok: ents.value.length > 0 || creditsOn.value, text: creditsOn.value ? "An entitlement, e.g. “pro” (optional when you only sell credits)" : "At least one entitlement, e.g. “pro”" },
  { ok: prods.value.some((p) => p.entitlement_ids.length > 0 || (creditsOn.value && p.credits > 0)), text: creditsOn.value ? "A product that unlocks an entitlement or gives credits" : "A product that unlocks an entitlement" },
  { ok: offs.value.some((o) => o.is_current && o.packages.length > 0), text: "A current offering with at least one package" },
]);
const ready = computed(() => steps.value.every((s) => s.ok));

// ---- store ids ----------------------------------------------------------------------------------
const idsDirty = computed(() => bundle.value !== savedIds.value.bundle || pkgName.value !== savedIds.value.pkg);
async function saveIds() {
  const { error } = await supabase.from("analytics_apps").update({
    bundle_id: bundle.value.trim() || null, package_name: pkgName.value.trim() || null,
  }).eq("id", props.id);
  if (error) return fail(error);
  savedIds.value = { bundle: bundle.value, pkg: pkgName.value };
  ElMessage.success("Saved");
}

// ---- entitlements -------------------------------------------------------------------------------
const entDlg = ref(false);
const entForm = ref({ key: "", name: "" });
const keyOk = computed(() => /^[a-z0-9_]{1,40}$/.test(entForm.value.key));
async function addEnt() {
  const { error } = await supabase.from("analytics_entitlements").insert({ app_id: props.id, key: entForm.value.key, name: entForm.value.name.trim() || null });
  if (error) return fail(error);
  entDlg.value = false; entForm.value = { key: "", name: "" }; await load();
}
async function delEnt(e: any) {
  try { await ElMessageBox.confirm(`Delete entitlement “${e.key}”? Products stop unlocking it, and apps that check it will see it as inactive.`, "Delete entitlement", { type: "warning", confirmButtonText: "Delete" }); } catch { return; }
  const { error } = await supabase.from("analytics_entitlements").delete().eq("id", e.id);
  if (error) return fail(error);
  await load();
}
const entName = (id: string) => ents.value.find((e) => e.id === id)?.key ?? "?";
const usedBy = (id: string) => prods.value.filter((p) => p.entitlement_ids.includes(id)).length;

// ---- products -----------------------------------------------------------------------------------
const prodDlg = ref(false);
const prodForm = ref<any>({ store: "apple", product_id: "", kind: "subscription", entitlement_ids: [] as string[], credits: null, cap: null });
async function addProd() {
  const f = prodForm.value;
  const { data, error } = await supabase.from("analytics_products")
    .insert({ app_id: props.id, store: f.store, product_id: f.product_id.trim(), kind: f.kind,
      credits: creditsOn.value && f.credits > 0 ? f.credits : null, credit_cap: creditsOn.value && f.kind === "subscription" && f.cap > 0 ? f.cap : null }).select("id").single();
  if (error) return fail(error);
  if (f.entitlement_ids.length) {
    const r = await supabase.from("analytics_product_entitlements").insert(f.entitlement_ids.map((eid: string) => ({ product_id: data!.id, entitlement_id: eid })));
    if (r.error) return fail(r.error);
  }
  prodDlg.value = false; prodForm.value = { store: "apple", product_id: "", kind: "subscription", entitlement_ids: [], credits: null, cap: null }; await load();
}
async function setProdEnts(p: any, next: string[]) {
  const add = next.filter((x) => !p.entitlement_ids.includes(x));
  const del = p.entitlement_ids.filter((x: string) => !next.includes(x));
  if (add.length) { const r = await supabase.from("analytics_product_entitlements").insert(add.map((eid) => ({ product_id: p.id, entitlement_id: eid }))); if (r.error) return fail(r.error); }
  if (del.length) { const r = await supabase.from("analytics_product_entitlements").delete().eq("product_id", p.id).in("entitlement_id", del); if (r.error) return fail(r.error); }
  p.entitlement_ids = next;
}
async function setCredits(p: any, patch: { credits?: number | null; credit_cap?: number | null }) {
  const clean: Record<string, number | null> = {};
  for (const [k, v] of Object.entries(patch)) clean[k] = v && v > 0 ? Math.floor(v) : null;
  const { error } = await supabase.from("analytics_products").update(clean).eq("id", p.id);
  if (error) { fail(error); await load(); return; }
  Object.assign(p, clean);
}
const kindName = (k: string) => (k === "consumable" ? "credit pack" : k);
async function delProd(p: any) {
  try { await ElMessageBox.confirm(`Delete product “${p.product_id}”? Packages that use its id keep working in the store, but it stops unlocking entitlements.`, "Delete product", { type: "warning", confirmButtonText: "Delete" }); } catch { return; }
  const { error } = await supabase.from("analytics_products").delete().eq("id", p.id);
  if (error) return fail(error);
  await load();
}
const appleProds = computed(() => prods.value.filter((p) => p.store === "apple"));
const googleProds = computed(() => prods.value.filter((p) => p.store === "google"));

// ---- offerings ----------------------------------------------------------------------------------
const offDlg = ref(false);
const offKey = ref("");
async function addOff() {
  const { error } = await supabase.from("analytics_offerings").insert({ app_id: props.id, key: offKey.value, is_current: offs.value.length === 0 });
  if (error) return fail(error);
  offDlg.value = false; offKey.value = ""; await load();
}
async function makeCurrent(o: any) {
  const a = await supabase.from("analytics_offerings").update({ is_current: false }).eq("app_id", props.id).eq("is_current", true);
  if (a.error) return fail(a.error);
  const b = await supabase.from("analytics_offerings").update({ is_current: true }).eq("id", o.id);
  if (b.error) return fail(b.error);
  ElMessage.success(`“${o.key}” is now the current offering. Apps pick it up on next launch, no update needed.`);
  await load();
}
async function delOff(o: any) {
  try { await ElMessageBox.confirm(`Delete offering “${o.key}” and its packages?${o.is_current ? " It is the current offering: apps will have no paywall until you choose another." : ""}`, "Delete offering", { type: "warning", confirmButtonText: "Delete" }); } catch { return; }
  const { error } = await supabase.from("analytics_offerings").delete().eq("id", o.id);
  if (error) return fail(error);
  await load();
}

const pkgDlg = ref(false);
const pkgOff = ref<any>(null);
const pkgForm = ref<any>({ kind: "monthly", apple: null, google: null });
function openPkg(o: any) { pkgOff.value = o; pkgForm.value = { kind: "monthly", apple: null, google: null }; pkgDlg.value = true; }
const pkgOk = computed(() => !!(pkgForm.value.apple || pkgForm.value.google));
async function addPkg() {
  const o = pkgOff.value;
  const { error } = await supabase.from("analytics_packages").insert({
    offering_id: o.id, kind: pkgForm.value.kind, position: o.packages.length,
    apple_product_id: pkgForm.value.apple, google_product_id: pkgForm.value.google,
  });
  if (error) return fail(error);
  pkgDlg.value = false; await load();
}
async function delPkg(p: any) {
  const { error } = await supabase.from("analytics_packages").delete().eq("id", p.id);
  if (error) return fail(error);
  await load();
}
async function movePkg(o: any, i: number, d: number) {
  const a = o.packages[i], b = o.packages[i + d];
  if (!a || !b) return;
  const r1 = await supabase.from("analytics_packages").update({ position: b.position }).eq("id", a.id);
  const r2 = await supabase.from("analytics_packages").update({ position: a.position }).eq("id", b.id);
  if (r1.error || r2.error) return fail(r1.error ?? r2.error);
  await load();
}
async function setPkg(p: any, patch: Record<string, unknown>) {
  const next = { ...p, ...patch };
  if (!next.apple_product_id && !next.google_product_id) { ElMessage.warning("A package needs a product on at least one store"); await load(); return; }
  const { error } = await supabase.from("analytics_packages").update(patch).eq("id", p.id);
  if (error) { fail(error); await load(); return; }
  Object.assign(p, patch);
}
const kindLabel = (k: string) => KINDS.find((x) => x.v === k)?.l ?? k;
const snippet = `Analytics.configure(appKey: "…", endpoint: "…/functions/v1/ingest")
Store.start()

let offerings = try await Store.offerings()
let outcome = try await Store.purchase(offerings.current!.package(.annual)!)

if Store.isEntitled("pro") { /* unlock */ }`;
</script>

<template>
  <div v-loading="loading">
    <el-card style="margin-bottom: 16px">
      <template #header><b>Setup checklist</b> <el-tag v-if="ready" type="success" size="small" style="margin-left: 8px">Ready</el-tag></template>
      <div v-for="s in steps" :key="s.text" class="step">
        <span class="dot" :class="{ ok: s.ok }">{{ s.ok ? "✓" : "" }}</span><span :class="{ muted: s.ok }">{{ s.text }}</span>
      </div>
      <p class="hint">The SDK validates every purchase on the server against these settings. Purchases made on a different app id are rejected.</p>
    </el-card>

    <el-card style="margin-bottom: 16px" header="Store ids">
      <el-form label-position="top" style="max-width: 560px">
        <el-form-item label="iOS bundle id"><el-input v-model="bundle" placeholder="com.company.app" /></el-form-item>
        <el-form-item label="Android package name (defaults to the bundle id when empty)"><el-input v-model="pkgName" placeholder="com.company.app" /></el-form-item>
        <el-button type="primary" :disabled="!idsDirty" @click="saveIds">Save</el-button>
      </el-form>
    </el-card>

    <el-card style="margin-bottom: 16px">
      <template #header><div class="row"><b>Entitlements</b><span class="muted small">What a purchase unlocks in your app, e.g. “pro”</span><div class="spacer" /><el-button size="small" type="primary" @click="entDlg = true">Add entitlement</el-button></div></template>
      <el-table :data="ents" size="small" empty-text="No entitlements yet. Add one, usually “pro”.">
        <el-table-column label="Key" width="200"><template #default="{ row }"><code>{{ row.key }}</code></template></el-table-column>
        <el-table-column prop="name" label="Name" min-width="160" />
        <el-table-column label="Products" width="110"><template #default="{ row }">{{ usedBy(row.id) }}</template></el-table-column>
        <el-table-column width="90" align="right"><template #default="{ row }"><el-button size="small" text type="danger" @click="delEnt(row)">Delete</el-button></template></el-table-column>
      </el-table>
    </el-card>

    <el-card style="margin-bottom: 16px">
      <template #header><div class="row"><b>Products</b><span class="muted small">Store product ids. Use the same id on both stores if you can.</span><span v-if="!creditsOn" class="muted small">· Selling credits? <a style="color: var(--sh-accent); cursor: pointer" @click="emit('goto', 'credits')">Turn on Credits</a></span><div class="spacer" /><el-button size="small" type="primary" @click="prodDlg = true">Add product</el-button></div></template>
      <el-table :data="prods" size="small" empty-text="No products yet. Add the product ids from App Store Connect / Google Play.">
        <el-table-column label="Store" width="130"><template #default="{ row }"><span class="pill">{{ row.store === "apple" ? "App Store" : "Google Play" }}</span></template></el-table-column>
        <el-table-column label="Product id" min-width="200"><template #default="{ row }"><code>{{ row.product_id }}</code></template></el-table-column>
        <el-table-column label="Type" width="120"><template #default="{ row }">{{ kindName(row.kind) }}</template></el-table-column>
        <el-table-column v-if="creditsOn" label="Credits" width="150">
          <template #default="{ row }">
            <el-input-number :model-value="row.credits ?? undefined" :min="0" :max="1000000" :controls="false" size="small" style="width: 100%"
              :placeholder="row.kind === 'subscription' ? 'per period' : row.kind === 'consumable' ? 'per pack' : '–'" @change="(v: number | undefined) => setCredits(row, { credits: v ?? null })" />
          </template>
        </el-table-column>
        <el-table-column v-if="creditsOn" label="Max held" width="120">
          <template #header><span title="Optional cap on the subscription credits one subscriber can hold at once">Max held</span></template>
          <template #default="{ row }">
            <el-input-number v-if="row.kind === 'subscription'" :model-value="row.credit_cap ?? undefined" :min="0" :max="10000000" :controls="false" size="small" style="width: 100%"
              placeholder="no cap" @change="(v: number | undefined) => setCredits(row, { credit_cap: v ?? null })" />
          </template>
        </el-table-column>
        <el-table-column label="Unlocks" min-width="240">
          <template #default="{ row }">
            <el-select :model-value="row.entitlement_ids" multiple size="small" placeholder="Nothing yet" style="width: 100%" @change="(v: string[]) => setProdEnts(row, v)">
              <el-option v-for="e in ents" :key="e.id" :value="e.id" :label="e.key" />
            </el-select>
          </template>
        </el-table-column>
        <el-table-column width="90" align="right"><template #default="{ row }"><el-button size="small" text type="danger" @click="delProd(row)">Delete</el-button></template></el-table-column>
      </el-table>
    </el-card>

    <el-card>
      <template #header><div class="row"><b>Offerings</b><span class="muted small">The paywall: packages shown to users. Switch the current one without an app update.</span><div class="spacer" /><el-button size="small" type="primary" @click="offDlg = true">Add offering</el-button></div></template>
      <el-empty v-if="!offs.length" description="No offerings yet. Create “default” and add your packages." :image-size="60" />
      <div v-for="o in offs" :key="o.id" class="off">
        <div class="row">
          <b><code>{{ o.key }}</code></b>
          <el-tag v-if="o.is_current" type="success" size="small">Current</el-tag>
          <div class="spacer" />
          <el-button v-if="!o.is_current" size="small" @click="makeCurrent(o)">Make current</el-button>
          <el-button size="small" @click="openPkg(o)">Add package</el-button>
          <el-button size="small" text type="danger" @click="delOff(o)">Delete</el-button>
        </div>
        <el-table :data="o.packages" size="small" empty-text="No packages yet" style="margin-top: 8px">
          <el-table-column label="Package" width="150">
            <template #default="{ row }">
              <el-select :model-value="row.kind" size="small" @change="(v: string) => setPkg(row, { kind: v })"><el-option v-for="k in KINDS" :key="k.v" :value="k.v" :label="k.l" /></el-select>
            </template>
          </el-table-column>
          <el-table-column label="App Store product" min-width="200">
            <template #default="{ row }">
              <el-select :model-value="row.apple_product_id" clearable size="small" placeholder="–" style="width: 100%" @change="(v: string | undefined) => setPkg(row, { apple_product_id: v || null })">
                <el-option v-for="p in appleProds" :key="p.id" :value="p.product_id" :label="p.product_id" />
              </el-select>
            </template>
          </el-table-column>
          <el-table-column label="Google Play product" min-width="200">
            <template #default="{ row }">
              <el-select :model-value="row.google_product_id" clearable size="small" placeholder="–" style="width: 100%" @change="(v: string | undefined) => setPkg(row, { google_product_id: v || null })">
                <el-option v-for="p in googleProds" :key="p.id" :value="p.product_id" :label="p.product_id" />
              </el-select>
            </template>
          </el-table-column>
          <el-table-column width="210" align="right">
            <template #default="{ row, $index }"><div style="white-space: nowrap">
              <el-button size="small" text :disabled="$index === 0" @click="movePkg(o, $index, -1)">↑</el-button>
              <el-button size="small" text :disabled="$index === o.packages.length - 1" @click="movePkg(o, $index, 1)">↓</el-button>
              <el-button size="small" text type="danger" @click="delPkg(row)">Remove</el-button></div>
            </template>
          </el-table-column>
        </el-table>
      </div>
    </el-card>

    <el-card style="margin-top: 16px" header="Use it in your app (Swift)"><pre class="snip">{{ snippet }}</pre></el-card>

    <el-dialog v-model="entDlg" title="Add entitlement" width="420px">
      <el-form label-position="top">
        <el-form-item label="Key" :error="entForm.key && !keyOk ? 'Lowercase letters, digits and _ (max 40)' : ''"><el-input v-model="entForm.key" placeholder="pro" /></el-form-item>
        <el-form-item label="Name (optional)"><el-input v-model="entForm.name" placeholder="Pro access" /></el-form-item>
      </el-form>
      <template #footer><el-button @click="entDlg = false">Cancel</el-button><el-button type="primary" :disabled="!keyOk" @click="addEnt">Add</el-button></template>
    </el-dialog>

    <el-dialog v-model="prodDlg" title="Add product" width="460px">
      <el-form label-position="top">
        <el-form-item label="Store"><el-radio-group v-model="prodForm.store"><el-radio-button value="apple">App Store</el-radio-button><el-radio-button value="google">Google Play</el-radio-button></el-radio-group></el-form-item>
        <el-form-item label="Product id">
          <el-input v-model="prodForm.product_id" :placeholder="prodForm.store === 'google' ? 'pro:yearly' : 'pro_yearly'" />
          <div v-if="prodForm.store === 'google'" class="hint">Google Play subscriptions: <code>productId:basePlanId</code>, e.g. <code>pro:yearly</code>. A one-time (lifetime) product is just its product id.</div>
        </el-form-item>
        <el-form-item label="Type"><el-radio-group v-model="prodForm.kind"><el-radio-button value="subscription">Subscription</el-radio-button><el-radio-button value="lifetime">Lifetime</el-radio-button><el-radio-button v-if="creditsOn" value="consumable">Credit pack</el-radio-button></el-radio-group>
          <div v-if="prodForm.kind === 'consumable'" class="hint">A one-time purchase that can be bought again and again. Create it as a consumable in App Store Connect / a managed product in Google Play.</div></el-form-item>
        <el-form-item v-if="creditsOn && prodForm.kind !== 'lifetime'" :label="prodForm.kind === 'consumable' ? 'Credits per pack' : 'Credits per paid period'"><el-input-number v-model="prodForm.credits" :min="0" :max="1000000" :controls="false" placeholder="0" style="width: 160px" /></el-form-item>
        <el-form-item v-if="creditsOn && prodForm.kind === 'subscription'" label="Most credits one subscriber can hold (optional)"><el-input-number v-model="prodForm.cap" :min="0" :max="10000000" :controls="false" placeholder="no cap" style="width: 160px" />
          <div class="hint">Subscription credits that are not used stay while the subscription is active. A cap stops them piling up.</div></el-form-item>
        <el-form-item v-if="prodForm.kind !== 'consumable'" label="Unlocks"><el-select v-model="prodForm.entitlement_ids" multiple style="width: 100%" placeholder="Choose entitlements"><el-option v-for="e in ents" :key="e.id" :value="e.id" :label="e.key" /></el-select></el-form-item>
      </el-form>
      <template #footer><el-button @click="prodDlg = false">Cancel</el-button><el-button type="primary" :disabled="!prodForm.product_id.trim()" @click="addProd">Add</el-button></template>
    </el-dialog>

    <el-dialog v-model="offDlg" title="Add offering" width="400px">
      <el-form label-position="top"><el-form-item label="Key"><el-input v-model="offKey" placeholder="default" /></el-form-item></el-form>
      <template #footer><el-button @click="offDlg = false">Cancel</el-button><el-button type="primary" :disabled="!/^[a-z0-9_]{1,40}$/.test(offKey)" @click="addOff">Add</el-button></template>
    </el-dialog>

    <el-dialog v-model="pkgDlg" :title="`Add package to “${pkgOff?.key}”`" width="460px">
      <el-form label-position="top">
        <el-form-item label="Package"><el-select v-model="pkgForm.kind" style="width: 100%"><el-option v-for="k in KINDS" :key="k.v" :value="k.v" :label="k.l" /></el-select></el-form-item>
        <el-form-item label="App Store product"><el-select v-model="pkgForm.apple" clearable style="width: 100%"><el-option v-for="p in appleProds" :key="p.id" :value="p.product_id" :label="p.product_id" /></el-select></el-form-item>
        <el-form-item label="Google Play product"><el-select v-model="pkgForm.google" clearable style="width: 100%"><el-option v-for="p in googleProds" :key="p.id" :value="p.product_id" :label="p.product_id" /></el-select></el-form-item>
        <p v-if="!appleProds.length && !googleProds.length" class="hint">Add products first.</p>
      </el-form>
      <template #footer><el-button @click="pkgDlg = false">Cancel</el-button><el-button type="primary" :disabled="!pkgOk" @click="addPkg">Add</el-button></template>
    </el-dialog>
  </div>
</template>

<style scoped>
.row { display: flex; align-items: center; gap: 10px; flex-wrap: wrap; }
.spacer { flex: 1; }
.small { font-size: 12px; }
.step { display: flex; align-items: center; gap: 10px; padding: 4px 0; font-size: 13.5px; }
.dot { width: 18px; height: 18px; border-radius: 50%; border: 1.5px solid var(--sh-border); display: grid; place-items: center; font-size: 11px; color: #fff; flex: none; }
.dot.ok { background: #16b394; border-color: #16b394; }
.pill { font-size: 12px; padding: 2px 8px; border-radius: 999px; border: 1px solid var(--sh-border); background: var(--sh-hover); color: var(--sh-text); white-space: nowrap; }
.off { padding: 14px 0; border-top: 1px solid var(--sh-border); }
.off:first-of-type { border-top: none; padding-top: 0; }
.snip { margin: 0; padding: 12px 14px; border-radius: 10px; background: var(--sh-hover); font-size: 12.5px; overflow-x: auto; }
</style>
