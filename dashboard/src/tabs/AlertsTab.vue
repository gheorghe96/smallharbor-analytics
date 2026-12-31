<script setup lang="ts">
import { ref, computed, onMounted } from "vue";
import { ElMessage, ElMessageBox } from "element-plus";
import { supabase } from "../supabase";
import { rel, fmtTime } from "../api";

const props = defineProps<{ id: string }>();
const rules = ref<any[]>([]);
const events = ref<any[]>([]);
const dlg = ref(false);
const form = ref<any>({});
const checks = ref<Record<string, any>>({});

const METRICS: Record<string, { label: string; unit: string; hint: string; threshold: number; window: number }> = {
  no_events: { label: "No events received", unit: "hours of silence", hint: "The SDK stopped sending: a broken release, a revoked key, an outage.", threshold: 6, window: 1 },
  active_users_drop: { label: "Active users drop", unit: "% drop", hint: "Active users in the window versus the window before it.", threshold: 30, window: 1 },
  new_users_drop: { label: "New users drop", unit: "% drop", hint: "Installs fell: a store problem, a broken first launch, ended campaign.", threshold: 40, window: 7 },
  revenue_drop: { label: "Revenue drop", unit: "% drop", hint: "Net revenue versus the window before it.", threshold: 30, window: 7 },
  paywall_conversion_drop: { label: "Paywall conversion drop", unit: "% drop", hint: "Share of users who saw the paywall and then bought, versus the window before.", threshold: 25, window: 7 },
  refunds_over: { label: "Refunds over a limit", unit: "refunds", hint: "A spike in refunds usually means a bad release or a pricing mistake.", threshold: 3, window: 7 },
  digest: { label: "Weekly summary", unit: "", hint: "Every Monday around 08:00 in the app's time zone: users, revenue and subscribers against the week before.", threshold: 0, window: 7 },
};

async function load() {
  const [r, e] = await Promise.all([
    supabase.from("analytics_alert_rules").select("*").eq("app_id", props.id).order("created_at"),
    supabase.from("analytics_alert_events").select("*").eq("app_id", props.id).order("fired_at", { ascending: false }).limit(50),
  ]);
  rules.value = r.data ?? []; events.value = e.data ?? [];
  // look at the feed = seen
  const unseen = events.value.filter((x) => !x.seen).map((x) => x.id);
  if (unseen.length) await supabase.from("analytics_alert_events").update({ seen: true }).in("id", unseen);
}
onMounted(load);

function add(metric = "no_events") {
  const m = METRICS[metric];
  form.value = { id: null, name: m.label, metric, threshold: m.threshold, window_days: m.window, environment: "release", webhook_url: "", cooldown_hours: 24, enabled: true };
  dlg.value = true;
}
function edit(r: any) { form.value = { ...r, webhook_url: r.webhook_url ?? "" }; dlg.value = true; }
function onMetric(m: string) { const d = METRICS[m]; form.value.threshold = d.threshold; form.value.window_days = d.window; if (!form.value.id) form.value.name = d.label; }
async function save() {
  const f = form.value;
  const row = { app_id: props.id, name: f.name.trim(), metric: f.metric, threshold: Number(f.threshold) || 0, window_days: f.window_days, environment: f.environment, webhook_url: f.webhook_url?.trim() || null, cooldown_hours: f.cooldown_hours, enabled: f.enabled };
  const { error } = f.id ? await supabase.from("analytics_alert_rules").update(row).eq("id", f.id) : await supabase.from("analytics_alert_rules").insert(row);
  if (error) return void ElMessage.error(error.message.includes("not allowed") ? "That webhook address is not allowed. Use a public https address." : error.message);
  dlg.value = false; await load();
}
async function remove(r: any) {
  try { await ElMessageBox.confirm(`Delete the alert “${r.name}”?`, "Delete alert", { type: "warning", confirmButtonText: "Delete" }); } catch { return; }
  await supabase.from("analytics_alert_rules").delete().eq("id", r.id); await load();
}
async function toggle(r: any, v: boolean) { await supabase.from("analytics_alert_rules").update({ enabled: v }).eq("id", r.id); r.enabled = v; }
async function check(r: any) {
  const { data, error } = await supabase.rpc("analytics_alert_check", { p_rule: r.id });
  if (error) return void ElMessage.error(error.message);
  checks.value = { ...checks.value, [r.id]: data?.[0] ?? null };
}
async function test(r: any) {
  const { data, error } = await supabase.rpc("analytics_alert_test", { p_rule: r.id });
  if (error) return void ElMessage.error(error.message);
  if (data) ElMessage.success("Test message sent"); else ElMessage.warning("Nothing was sent: add a webhook address first");
}
const unit = computed(() => METRICS[form.value.metric]?.unit ?? "");
const hook = (r: any) => (r.webhook_url ? new URL(r.webhook_url).host : "dashboard only");
</script>

<template>
  <div class="grid2">
    <el-card>
      <template #header>
        <div class="card-head"><span class="grow">Alert rules</span>
          <el-dropdown trigger="click" @command="add"><el-button type="primary" size="small">Add alert ▾</el-button>
            <template #dropdown><el-dropdown-menu><el-dropdown-item v-for="(m, k) in METRICS" :key="k" :command="k">{{ m.label }}</el-dropdown-item></el-dropdown-menu></template></el-dropdown></div>
      </template>
      <el-empty v-if="!rules.length" description="No alerts yet. Start with “No events received”: it tells you when tracking breaks." :image-size="56" />
      <div v-for="r in rules" :key="r.id" class="rule">
        <div class="top">
          <el-switch :model-value="r.enabled" size="small" @change="(v: any) => toggle(r, !!v)" />
          <b class="nm">{{ r.name }}</b>
          <el-tag size="small" type="info">{{ r.environment }}</el-tag>
          <span class="grow" />
          <el-button size="small" text @click="check(r)">Check now</el-button>
          <el-button size="small" text @click="edit(r)">Edit</el-button>
          <el-button size="small" text type="danger" @click="remove(r)">Delete</el-button>
        </div>
        <div class="muted small">{{ METRICS[r.metric]?.label }}<span v-if="r.metric !== 'digest'"> · {{ r.threshold }} {{ METRICS[r.metric]?.unit }}<span v-if="!['no_events'].includes(r.metric)"> · window {{ r.window_days }}d</span></span> · to {{ hook(r) }}
          <span v-if="r.last_fired_at"> · last fired {{ rel(r.last_fired_at) }}</span></div>
        <div v-if="checks[r.id] !== undefined" class="chk" :class="{ bad: checks[r.id]?.breached }">
          {{ checks[r.id] ? (checks[r.id].breached ? "Would fire now: " : "All fine now. ") + checks[r.id].message : "Could not check" }}</div>
      </div>
      <p class="hint">Rules are checked hourly. Each rule waits out its cool-down before it can fire again. Messages go to the feed here and, if you add a webhook, to Slack, Discord, Zapier, Make or an <code>https://ntfy.sh/your-topic</code> address (a push to your phone with the ntfy app). There is no email: it would need a paid mail service.</p>
    </el-card>

    <el-card>
      <template #header><div class="card-head"><span class="grow">Recent alerts</span></div></template>
      <el-empty v-if="!events.length" description="Nothing has fired" :image-size="56" />
      <div v-for="e in events" :key="e.id" class="ev">
        <div class="when">{{ fmtTime(e.fired_at) }} · {{ e.rule_name }}<el-tag v-if="e.delivery !== 'none'" size="small" :type="e.delivery === 'queued' ? 'success' : 'danger'" style="margin-left: 6px">{{ e.delivery === "queued" ? "sent" : "send failed" }}</el-tag></div>
        <div>{{ e.message }}</div>
      </div>
    </el-card>
  </div>

  <el-dialog v-model="dlg" :title="form.id ? 'Edit alert' : 'New alert'" width="520px">
    <el-form label-position="top" @submit.prevent>
      <el-form-item label="What to watch"><el-select v-model="form.metric" :disabled="!!form.id" style="width: 100%" @change="onMetric"><el-option v-for="(m, k) in METRICS" :key="k" :value="k" :label="m.label" /></el-select>
        <div class="muted small" style="margin-top: 4px">{{ METRICS[form.metric]?.hint }}</div></el-form-item>
      <el-form-item label="Name"><el-input v-model="form.name" maxlength="80" /></el-form-item>
      <el-form-item v-if="form.metric !== 'digest'" :label="`Fire at (${unit})`"><el-input-number v-model="form.threshold" :min="0" :max="100000" /></el-form-item>
      <el-form-item v-if="!['no_events', 'digest'].includes(form.metric)" label="Compare over"><el-select v-model="form.window_days" style="width: 160px"><el-option :value="1" label="1 day" /><el-option :value="3" label="3 days" /><el-option :value="7" label="7 days" /><el-option :value="14" label="14 days" /><el-option :value="30" label="30 days" /></el-select></el-form-item>
      <el-form-item label="Data"><el-radio-group v-model="form.environment"><el-radio-button value="release">Release</el-radio-button><el-radio-button value="debug">Debug</el-radio-button></el-radio-group></el-form-item>
      <el-form-item label="Webhook (optional)"><el-input v-model="form.webhook_url" placeholder="https://hooks.slack.com/…  or  https://ntfy.sh/my-topic" /></el-form-item>
      <el-form-item v-if="form.metric !== 'digest'" label="Don't repeat for"><el-select v-model="form.cooldown_hours" style="width: 160px"><el-option :value="1" label="1 hour" /><el-option :value="6" label="6 hours" /><el-option :value="24" label="1 day" /><el-option :value="72" label="3 days" /><el-option :value="168" label="7 days" /></el-select></el-form-item>
    </el-form>
    <template #footer>
      <el-button v-if="form.id && form.webhook_url" @click="test(form)">Send test</el-button>
      <el-button @click="dlg = false">Cancel</el-button><el-button type="primary" :disabled="!form.name?.trim()" @click="save">Save</el-button>
    </template>
  </el-dialog>
</template>

<style scoped>
.rule { padding: 12px 0; border-bottom: 1px solid var(--sh-border); }
.rule:last-of-type { border-bottom: none; }
.top { display: flex; align-items: center; gap: 8px; flex-wrap: wrap; }
.grow { flex: 1; }
.small { font-size: 12.5px; margin-top: 2px; }
.chk { margin-top: 8px; padding: 8px 10px; border-radius: 8px; background: rgba(22, 179, 148, .1); font-size: 12.5px; }
.chk.bad { background: rgba(239, 91, 123, .12); }
.ev { padding: 10px 0; border-bottom: 1px solid var(--sh-border); font-size: 13px; }
.ev:last-child { border-bottom: none; }
.when { font-size: 12px; color: var(--sh-muted); margin-bottom: 2px; }
</style>
