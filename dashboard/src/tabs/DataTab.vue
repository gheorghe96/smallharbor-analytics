<script setup lang="ts">
import { ref, computed, onMounted, watch } from "vue";
import { ElMessage, ElMessageBox } from "element-plus";
import { supabase } from "../supabase";
import { rel, fmtTime, compact } from "../api";
import { env } from "../env";
import KpiCard from "../components/KpiCard.vue";

const props = defineProps<{ id: string }>();
const emit = defineEmits<{ (e: "goto", tab: string): void }>();
const health = ref<any>(null);
const tz = ref("UTC");
const savedTz = ref("UTC");
const zones = (Intl as any).supportedValuesOf ? ((Intl as any).supportedValuesOf("timeZone") as string[]) : ["UTC"];
const notes = ref<any[]>([]);
const links = ref<any[]>([]);
const noteForm = ref({ day: new Date().toISOString().slice(0, 10), label: "", kind: "note" });
const newLink = ref("");
const linkDlg = ref(false);

async function load() {
  const [h, a, n, l] = await Promise.all([
    supabase.rpc("analytics_sdk_health", { p_app: props.id, p_env: env.value }),
    supabase.from("analytics_apps").select("timezone").eq("id", props.id).single(),
    supabase.from("analytics_annotations").select("*").eq("app_id", props.id).order("day", { ascending: false }).limit(100),
    supabase.from("analytics_share_links").select("*").eq("app_id", props.id).order("created_at", { ascending: false }),
  ]);
  health.value = h.data; tz.value = savedTz.value = a.data?.timezone ?? "UTC"; notes.value = n.data ?? []; links.value = l.data ?? [];
}
onMounted(load);
watch(env, load);

const status = computed(() => {
  const h = health.value; if (!h) return null;
  if (!h.last_event_at) return { tone: "bad", text: "No events received yet" };
  const mins = (Date.now() - new Date(h.last_event_at).getTime()) / 60000;
  if (mins > 360) return { tone: "bad", text: `Silent for ${Math.round(mins / 60)} hours` };
  if (mins > 90) return { tone: "warn", text: `Last event ${Math.round(mins)} minutes ago` };
  return { tone: "ok", text: "Receiving events" };
});

async function saveTz() {
  try { await ElMessageBox.confirm(`Daily numbers will use ${tz.value} days from now on. Past days are re-counted, so charts will shift slightly.`, "Change time zone", { confirmButtonText: "Change" }); } catch { tz.value = savedTz.value; return; }
  const { error } = await supabase.from("analytics_apps").update({ timezone: tz.value }).eq("id", props.id);
  if (error) { ElMessage.error(error.message); tz.value = savedTz.value; return; }
  savedTz.value = tz.value; ElMessage.success("Time zone changed");
}
async function addNote() {
  if (!noteForm.value.label.trim()) return;
  const { error } = await supabase.from("analytics_annotations").insert({ app_id: props.id, day: noteForm.value.day, label: noteForm.value.label.trim().slice(0, 80), kind: noteForm.value.kind });
  if (error) return void ElMessage.error(error.message);
  noteForm.value.label = ""; await load();
}
async function delNote(n: any) { await supabase.from("analytics_annotations").delete().eq("id", n.id); await load(); }

async function createLink() {
  let name: string;
  try { name = (await ElMessageBox.prompt("Who is it for? (only you see this name)", "New share link", { inputValue: "Shared overview", confirmButtonText: "Create" })).value; } catch { return; }
  const { data, error } = await supabase.rpc("analytics_create_share_link", { p_app: props.id, p_name: name, p_days: null });
  if (error) return void ElMessage.error(error.message);
  newLink.value = `${location.origin}${location.pathname}#/share/${data}`; linkDlg.value = true; await load();
}
async function revoke(l: any) {
  try { await ElMessageBox.confirm(`Revoke “${l.name}”? Anyone with that link loses access immediately.`, "Revoke link", { type: "warning", confirmButtonText: "Revoke" }); } catch { return; }
  await supabase.rpc("analytics_revoke_share_link", { p_id: l.id }); await load();
}
async function copy(t: string) { await navigator.clipboard.writeText(t); ElMessage.success("Copied"); }
const state = (l: any) => (l.revoked_at ? "revoked" : l.expires_at && new Date(l.expires_at) < new Date() ? "expired" : "active");
</script>

<template>
  <el-card v-if="health" style="margin-bottom: 16px">
    <template #header><div class="card-head"><span class="grow">Data health</span><el-tag :type="status?.tone === 'ok' ? 'success' : status?.tone === 'warn' ? 'warning' : 'danger'">{{ status?.text }}</el-tag></div></template>
    <div class="kpis">
      <KpiCard label="Last event" :value="health.last_event_at ? rel(health.last_event_at) : '–'" :sub="health.last_event_at ? fmtTime(health.last_event_at) : 'nothing yet'" />
      <KpiCard label="Events, last hour" :value="compact(Number(health.events_1h))" />
      <KpiCard label="Events, 24 hours" :value="compact(Number(health.events_24h))" :delta="Number(health.events_prev_24h) ? Math.round(((Number(health.events_24h) - Number(health.events_prev_24h)) / Number(health.events_prev_24h)) * 1000) / 10 : null" sub="vs the 24 hours before" accent="#16b394" />
      <KpiCard label="Active users, 24 h" :value="health.active_24h" accent="#9b6bff" />
      <KpiCard label="Silent hours" :value="`${health.silent_hours} / 24`" :sub="Number(health.silent_hours) > 12 ? 'long gaps: low traffic or tracking broken' : 'hours with no events at all'" accent="#f5a524" />
    </div>
    <div class="grid2" style="margin-bottom: 0">
      <div><div class="muted small" style="margin-bottom: 6px">App versions seen in the last 7 days</div>
        <div v-for="v in health.versions" :key="v.version" class="vr"><code>{{ v.version }}</code><span>{{ v.users }} users</span><span class="muted">last {{ rel(v.last_seen) }}</span></div>
        <div v-if="!health.versions.length" class="muted small">None</div></div>
      <div><div class="muted small" style="margin-bottom: 6px">Platforms</div>
        <div v-for="v in health.platforms" :key="v.platform" class="vr"><code>{{ v.platform }}</code><span>{{ v.users }} users</span></div>
        <p class="hint">If a version you shipped is missing here, its users are not sending events: check that release's SDK setup. <a @click="emit('goto', 'alerts')">Alerts</a> can warn you about this automatically.</p></div>
    </div>
  </el-card>

  <div class="grid2">
    <el-card>
      <template #header>Time zone</template>
      <p class="muted small" style="margin-top: 0">Days in every chart and cohort are cut at midnight in this zone. Default is UTC.</p>
      <div style="display: flex; gap: 8px">
        <el-select v-model="tz" filterable style="flex: 1"><el-option v-for="z in zones" :key="z" :value="z" :label="z" /></el-select>
        <el-button type="primary" :disabled="tz === savedTz" @click="saveTz">Change</el-button>
      </div>
    </el-card>

    <el-card>
      <template #header><div class="card-head"><span class="grow">Share a read-only overview</span><el-button size="small" type="primary" @click="createLink">New link</el-button></div></template>
      <p class="muted small" style="margin-top: 0">A link anyone can open without logging in. It shows totals and charts only: no users, no events, nothing editable. Revoke it any time.</p>
      <el-table :data="links" size="small" empty-text="No links yet">
        <el-table-column prop="name" label="Name" min-width="130" />
        <el-table-column label="Status" width="90"><template #default="{ row }"><el-tag size="small" :type="state(row) === 'active' ? 'success' : 'info'">{{ state(row) }}</el-tag></template></el-table-column>
        <el-table-column label="Last viewed" width="110"><template #default="{ row }">{{ row.last_viewed_at ? rel(row.last_viewed_at) : "never" }}</template></el-table-column>
        <el-table-column width="80" align="right"><template #default="{ row }"><el-button v-if="state(row) === 'active'" size="small" text type="danger" @click="revoke(row)">Revoke</el-button></template></el-table-column>
      </el-table>
      <p class="hint">The link itself is shown once, when you create it. If you lose it, revoke it and make a new one.</p>
    </el-card>
  </div>

  <el-card>
    <template #header>Notes on the charts</template>
    <p class="muted small" style="margin-top: 0">Mark a day (a release, a price change, a campaign) and it shows as a line on the Overview and Revenue charts. New app versions are marked automatically.</p>
    <div style="display: flex; gap: 8px; flex-wrap: wrap; margin-bottom: 12px">
      <el-date-picker v-model="noteForm.day" type="date" value-format="YYYY-MM-DD" :clearable="false" style="width: 150px" />
      <el-select v-model="noteForm.kind" style="width: 120px"><el-option value="note" label="Note" /><el-option value="release" label="Release" /><el-option value="price" label="Price" /><el-option value="campaign" label="Campaign" /></el-select>
      <el-input v-model="noteForm.label" maxlength="80" placeholder="What happened?" style="flex: 1; min-width: 200px" @keyup.enter="addNote" />
      <el-button type="primary" :disabled="!noteForm.label.trim()" @click="addNote">Add</el-button>
    </div>
    <el-table :data="notes" size="small" empty-text="No notes yet" max-height="320">
      <el-table-column prop="day" label="Day" width="120" />
      <el-table-column label="Type" width="100"><template #default="{ row }"><el-tag size="small" type="info">{{ row.kind }}</el-tag></template></el-table-column>
      <el-table-column prop="label" label="Note" min-width="200" />
      <el-table-column width="80" align="right"><template #default="{ row }"><el-button size="small" text type="danger" @click="delNote(row)">Delete</el-button></template></el-table-column>
    </el-table>
  </el-card>

  <el-dialog v-model="linkDlg" title="Your share link" width="560px">
    <p style="margin-top: 0">Copy it now: it is shown once.</p>
    <div class="keybox"><code>{{ newLink }}</code></div>
    <template #footer><el-button @click="copy(newLink)">Copy</el-button><el-button type="primary" @click="linkDlg = false; newLink = ''">Done</el-button></template>
  </el-dialog>
</template>

<style scoped>
.small { font-size: 12.5px; }
.vr { display: flex; gap: 14px; align-items: center; padding: 6px 0; border-bottom: 1px solid var(--sh-border); font-size: 13px; }
.vr code { min-width: 80px; }
.keybox { padding: 12px 14px; border-radius: 10px; background: var(--sh-hover); word-break: break-all; }
a { color: var(--sh-accent); cursor: pointer; }
</style>
