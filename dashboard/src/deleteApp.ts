import { ElMessage, ElMessageBox } from "element-plus";
import { supabase } from "./supabase";

/**
 * Permanently deletes an app and everything under it (users, events, purchases, subscriptions, notifications).
 * The owner must type the app's name to confirm. Resolves true when the app was deleted.
 */
export async function deleteApp(app: { id: string; name: string }, users?: number): Promise<boolean> {
  const scope = users != null ? ` Its ${users} user${users === 1 ? "" : "s"} and all their events, purchases and subscriptions will be lost.` : " All its users, events, purchases and subscriptions will be lost.";
  try {
    await ElMessageBox.prompt(
      `This permanently deletes "${app.name}".${scope} It cannot be undone. Type the app name to confirm.`,
      "Delete app",
      {
        type: "warning", confirmButtonText: "Delete forever", confirmButtonClass: "el-button--danger",
        inputPlaceholder: app.name,
        inputValidator: (v: string) => v.trim() === app.name || "The name doesn't match",
      },
    );
  } catch { return false; }
  const { error } = await supabase.from("analytics_apps").delete().eq("id", app.id);
  if (error) { ElMessage.error(error.message); return false; }
  ElMessage.success(`${app.name} deleted`);
  return true;
}
