<script setup lang="ts">
import { ref, watch, onMounted } from "vue";
import { useRouter } from "vue-router";
import { supabase } from "../supabase";
import { rel, money, short } from "../api";
import { env } from "../env";

const props = defineProps<{ id: string }>();
const router = useRouter();
const users = ref<any[]>([]);
const total = ref(0);
const page = ref(1); const pageSize = 25;
const q = ref(""); const platform = ref(""); const country = ref("");
const paying = ref(false);
const sort = ref("last_seen");

async function load() {
  let qb = supabase.from("analytics_users").select("*", { count: "exact" }).eq("app_id", props.id).eq("environment", env.value);
  const term = q.value.trim().toLowerCase();
  if (term) {
    if (/^[0-9a-f-]{1,36}$/.test(term)) {
      // user ids are UUIDs: match a prefix by range
      const hex = term.replace(/-/g, "");
      const pad = (c: string) => (hex + c.repeat(32)).slice(0, 32).replace(/^(.{8})(.{4})(.{4})(.{4})(.{12})$/, "$1-$2-$3-$4-$5");
      qb = qb.or(`and(user_id.gte.${pad("0")},user_id.lte.${pad("f")}),external_id.ilike.%${term}%`);
    } else qb = qb.ilike("external_id", `%${term}%`);
  }
  if (platform.value) qb = qb.eq("platform", platform.value);
  if (country.value) qb = qb.eq("country", country.value.toUpperCase());
  if (paying.value) qb = qb.gt("revenue_usd", 0);
  const from = (page.value - 1) * pageSize;
  const { data, count } = await qb.order(sort.value, { ascending: false }).range(from, from + pageSize - 1);
  users.value = data ?? []; total.value = count ?? 0;
}
onMounted(load);
watch([env, platform, paying, sort], () => { page.value = 1; load(); });
watch(page, load);
let t: any;
watch([q, country], () => { clearTimeout(t); t = setTimeout(() => { page.value = 1; load(); }, 300); });
</script>

<template>
  <el-card>
    <div style="display: flex; gap: 8px; margin-bottom: 12px; flex-wrap: wrap">
      <el-input v-model="q" placeholder="Search user id or account id" clearable style="width: 260px" />
      <el-select v-model="platform" placeholder="Platform" clearable style="width: 130px">
        <el-option value="ios" label="iOS" /><el-option value="android" label="Android" /><el-option value="macos" label="macOS" />
      </el-select>
      <el-input v-model="country" placeholder="Country (MD)" clearable style="width: 130px" maxlength="2" />
      <el-checkbox v-model="paying" border>Paying only</el-checkbox>
      <el-select v-model="sort" style="width: 170px">
        <el-option value="last_seen" label="Sort: last seen" /><el-option value="first_seen" label="Sort: newest" />
        <el-option value="revenue_usd" label="Sort: revenue" /><el-option value="session_count" label="Sort: sessions" />
      </el-select>
    </div>
    <el-table :data="users" size="small" @row-click="(r: any) => router.push(`/apps/${id}/users/${r.user_id}`)" style="cursor: pointer">
      <el-table-column label="User" min-width="150"><template #default="{ row }">
        <code>{{ short(row.user_id) }}</code><span v-if="row.external_id" style="color: var(--sh-muted)"> · {{ row.external_id }}</span>
      </template></el-table-column>
      <el-table-column label="Last seen" width="100"><template #default="{ row }">{{ rel(row.last_seen) }}</template></el-table-column>
      <el-table-column label="First seen" width="100"><template #default="{ row }">{{ new Date(row.first_seen).toLocaleDateString() }}</template></el-table-column>
      <el-table-column prop="platform" label="OS" width="72" />
      <el-table-column prop="app_version" label="Version" width="78" />
      <el-table-column prop="country" label="Country" width="78" />
      <el-table-column prop="session_count" label="Sessions" width="82" />
      <el-table-column label="Revenue" width="88"><template #default="{ row }"><b v-if="row.revenue_usd > 0">{{ money(row.revenue_usd) }}</b><span v-else style="color: var(--sh-muted)">–</span></template></el-table-column>
    </el-table>
    <el-pagination v-model:current-page="page" :page-size="pageSize" :total="total" layout="prev, pager, next, total" style="margin-top: 12px" />
  </el-card>
</template>
