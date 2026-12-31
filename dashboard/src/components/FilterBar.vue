<script setup lang="ts">
import { ref, computed, onMounted, watch } from "vue";
import { ElMessage, ElMessageBox } from "element-plus";
import { supabase } from "../supabase";
import { env } from "../env";
import { filter, filterCount, activeFilter, clearFilter, saveFilter, type Filter } from "../filterState";

const props = defineProps<{ app: string }>();
const open = ref(false);
const opts = ref<any>({ platform: [], country: [], app_version: [], os_version: [], locale: [], props: {} });
const segments = ref<any[]>([]);
const propKey = ref("");
const propVal = ref("");

async function loadOptions() {
  const { data } = await supabase.rpc("analytics_filter_options", { p_app: props.app, p_env: env.value });
  if (data) opts.value = data;
}
async function loadSegments() {
  segments.value = (await supabase.from("analytics_segments").select("*").eq("app_id", props.app).order("created_at")).data ?? [];
}
onMounted(() => { loadOptions(); loadSegments(); });
watch(env, loadOptions);
watch(filter, () => saveFilter(props.app), { deep: true });

const multi: { k: keyof Filter; label: string }[] = [
  { k: "platform", label: "Platform" }, { k: "country", label: "Country" }, { k: "app_version", label: "App version" },
  { k: "os_version", label: "OS version" }, { k: "locale", label: "Locale" },
];
const tri = (k: "paying" | "has_account") => (filter.value[k] === undefined ? "any" : filter.value[k] ? "yes" : "no");
const setTri = (k: "paying" | "has_account", v: string) => { if (v === "any") delete filter.value[k]; else filter.value[k] = v === "yes"; };
const propKeys = computed(() => Object.keys(opts.value.props ?? {}));
const propValues = computed<string[]>(() => opts.value.props?.[propKey.value] ?? []);
function addProp() {
  if (!propKey.value || !propVal.value) return;
  filter.value.props = { ...(filter.value.props ?? {}), [propKey.value]: propVal.value };
  propKey.value = ""; propVal.value = "";
}
function dropProp(k: string) {
  const p = { ...(filter.value.props ?? {}) }; delete p[k];
  filter.value.props = p;
}

// what is applied, as readable chips
const chips = computed(() => {
  const f = activeFilter.value;
  const out: { key: string; text: string; off: () => void }[] = [];
  if (!f) return out;
  for (const m of multi) {
    const v = f[m.k] as string[] | undefined;
    if (v?.length) out.push({ key: m.k, text: `${m.label}: ${v.join(", ")}`, off: () => delete filter.value[m.k] });
  }
  if (f.paying !== undefined) out.push({ key: "paying", text: f.paying ? "Paying users" : "Not paying", off: () => delete filter.value.paying });
  if (f.has_account !== undefined) out.push({ key: "acc", text: f.has_account ? "Signed in" : "Anonymous", off: () => delete filter.value.has_account });
  if (f.new_days) out.push({ key: "new", text: `New in last ${f.new_days} days`, off: () => delete filter.value.new_days });
  for (const [k, v] of Object.entries(f.props ?? {})) out.push({ key: "p" + k, text: `${k} = ${v}`, off: () => dropProp(k) });
  return out;
});

const current = ref("");
function applySegment(id: string) {
  const seg = segments.value.find((s) => s.id === id);
  filter.value = seg ? JSON.parse(JSON.stringify(seg.filter)) : {};
  current.value = id || "";
}
async function saveSegment() {
  if (!activeFilter.value) return;
  let name: string;
  try {
    name = (await ElMessageBox.prompt("Name this segment", "Save segment", { inputPattern: /\S/, inputErrorMessage: "Give it a name", confirmButtonText: "Save" })).value;
  } catch { return; }
  const { data, error } = await supabase.from("analytics_segments").insert({ app_id: props.app, name: name.trim().slice(0, 60), filter: activeFilter.value }).select().single();
  if (error) return void ElMessage.error(error.message);
  await loadSegments(); current.value = data.id; ElMessage.success("Segment saved");
}
async function deleteSegment() {
  const seg = segments.value.find((s) => s.id === current.value);
  if (!seg) return;
  try { await ElMessageBox.confirm(`Delete the segment “${seg.name}”?`, "Delete segment", { type: "warning", confirmButtonText: "Delete" }); } catch { return; }
  await supabase.from("analytics_segments").delete().eq("id", seg.id);
  current.value = ""; await loadSegments();
}
// editing the filter by hand detaches it from the chosen segment
watch(() => JSON.stringify(activeFilter.value), () => {
  const seg = segments.value.find((s) => s.id === current.value);
  if (seg && JSON.stringify(seg.filter) !== JSON.stringify(activeFilter.value)) current.value = "";
});
</script>

<template>
  <div class="fbar">
    <el-popover v-model:visible="open" trigger="click" :width="400" placement="bottom-start">
      <template #reference>
        <el-button :type="filterCount ? 'primary' : 'default'" plain>
          <svg width="14" height="14" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" style="margin-right: 6px"><path d="M3 4h18l-7 8v6l-4 2v-8L3 4z" /></svg>
          Filter<span v-if="filterCount" class="n">{{ filterCount }}</span>
        </el-button>
      </template>
      <div class="pop">
        <div v-for="m in multi" :key="m.k" class="line">
          <label>{{ m.label }}</label>
          <el-select v-model="(filter as any)[m.k]" multiple filterable collapse-tags collapse-tags-tooltip :max-collapse-tags="2" placeholder="Any" size="small" style="flex: 1">
            <el-option v-for="o in opts[m.k]" :key="o" :value="o" :label="o" />
          </el-select>
        </div>
        <div class="line"><label>Paying</label>
          <el-radio-group :model-value="tri('paying')" size="small" @update:model-value="(v: any) => setTri('paying', v)">
            <el-radio-button value="any">Any</el-radio-button><el-radio-button value="yes">Paying</el-radio-button><el-radio-button value="no">Free</el-radio-button>
          </el-radio-group></div>
        <div class="line"><label>Account</label>
          <el-radio-group :model-value="tri('has_account')" size="small" @update:model-value="(v: any) => setTri('has_account', v)">
            <el-radio-button value="any">Any</el-radio-button><el-radio-button value="yes">Signed in</el-radio-button><el-radio-button value="no">Anonymous</el-radio-button>
          </el-radio-group></div>
        <div class="line"><label>New users</label>
          <el-select v-model="filter.new_days" clearable placeholder="All users" size="small" style="flex: 1">
            <el-option :value="7" label="First seen in last 7 days" /><el-option :value="30" label="First seen in last 30 days" /><el-option :value="90" label="First seen in last 90 days" />
          </el-select></div>
        <div v-if="propKeys.length" class="line"><label>Property</label>
          <el-select v-model="propKey" placeholder="Key" size="small" style="width: 120px" @change="propVal = ''"><el-option v-for="k in propKeys" :key="k" :value="k" :label="k" /></el-select>
          <el-select v-model="propVal" filterable allow-create placeholder="Value" size="small" style="flex: 1" :disabled="!propKey"><el-option v-for="v in propValues" :key="v" :value="v" :label="v" /></el-select>
          <el-button size="small" :disabled="!propKey || !propVal" @click="addProp">Add</el-button></div>
        <div class="actions">
          <el-button size="small" text @click="clearFilter">Clear all</el-button>
          <span style="flex: 1" />
          <el-button size="small" :disabled="!filterCount" @click="saveSegment">Save as segment</el-button>
          <el-button size="small" type="primary" @click="open = false">Done</el-button>
        </div>
      </div>
    </el-popover>

    <el-select :model-value="current" placeholder="Segments" clearable style="width: 170px" @update:model-value="(v: string) => applySegment(v)">
      <el-option v-for="s in segments" :key="s.id" :value="s.id" :label="s.name" />
    </el-select>
    <el-button v-if="current" text size="small" @click="deleteSegment">Delete segment</el-button>

    <span v-for="c in chips" :key="c.key" class="chip">{{ c.text }}<button title="Remove" @click="c.off()">×</button></span>
    <span v-if="chips.length" class="hintx">Every report here uses these filters.</span>
  </div>
</template>

<style scoped>
.fbar { display: flex; flex-wrap: wrap; align-items: center; gap: 8px; margin-bottom: 16px; }
.n { margin-left: 6px; background: var(--sh-accent); color: #fff; border-radius: 999px; font-size: 11px; padding: 0 6px; line-height: 17px; }
.pop { display: flex; flex-direction: column; gap: 10px; }
.line { display: flex; align-items: center; gap: 8px; }
.line label { width: 76px; flex: none; font-size: 12.5px; color: var(--sh-muted); }
.actions { display: flex; align-items: center; gap: 6px; border-top: 1px solid var(--sh-border); padding-top: 10px; margin-top: 2px; }
.chip { display: inline-flex; align-items: center; gap: 4px; background: var(--sh-accent-soft); color: var(--sh-accent); border-radius: 999px; padding: 3px 4px 3px 10px; font-size: 12.5px; }
.chip button { border: none; background: none; color: inherit; cursor: pointer; font-size: 15px; line-height: 1; padding: 0 6px; }
.hintx { font-size: 12px; color: var(--sh-muted); }
</style>
