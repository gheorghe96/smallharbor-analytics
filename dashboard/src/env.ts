import { ref, watch } from "vue";

export type Env = "release" | "debug";
const saved = localStorage.getItem("sh-env");
/** Shared Debug / Release switch for every dashboard query. */
export const env = ref<Env>(saved === "debug" ? "debug" : "release");
watch(env, (v) => localStorage.setItem("sh-env", v));
