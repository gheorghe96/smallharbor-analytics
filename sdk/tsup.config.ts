import { defineConfig } from "tsup";
export default defineConfig({
  entry: ["src/index.ts", "src/expo-router.ts"],
  format: ["cjs"],
  dts: true,
  clean: true,
  sourcemap: true,
  external: ["expo-application", "expo-iap", "expo-device", "react", "react-native", "expo-router", "@react-native-async-storage/async-storage"],
});
