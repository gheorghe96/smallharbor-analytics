import { createRouter, createWebHashHistory } from "vue-router";
import { supabase } from "./supabase";

// Hash history: static hosting has no SPA fallback for deep links.
export const router = createRouter({
  history: createWebHashHistory("/dashboard/"),
  routes: [
    { path: "/login", component: () => import("./views/Login.vue") },
    { path: "/", component: () => import("./views/Apps.vue") },
    { path: "/docs", component: () => import("./views/Docs.vue") },
    { path: "/apps/:id", component: () => import("./views/AppDetail.vue"), props: true },
    { path: "/:pathMatch(.*)*", redirect: "/" },
    { path: "/apps/:id/users/:userId", component: () => import("./views/UserDetail.vue"), props: true },
  ],
});

router.beforeEach(async (to) => {
  const { data } = await supabase.auth.getSession();
  if (!data.session && to.path !== "/login") return "/login";
  if (data.session && to.path === "/login") return "/";
});
