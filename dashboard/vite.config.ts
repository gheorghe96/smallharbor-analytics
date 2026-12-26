import { defineConfig } from "vite";
import vue from "@vitejs/plugin-vue";
// Served at https://smallharbor.app/dashboard/
export default defineConfig({ base: "/dashboard/", plugins: [vue()], build: { chunkSizeWarningLimit: 1500 } });
