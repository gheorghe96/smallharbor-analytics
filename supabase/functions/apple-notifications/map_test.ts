import { assertEquals } from "jsr:@std/assert@1";
import { mapNotification } from "./map.ts";

Deno.test("ONE_TIME_CHARGE (a consumable credit pack) is a purchase by transaction id", () => {
  assertEquals(mapNotification({ notificationType: "ONE_TIME_CHARGE" }, { transactionId: "77", type: "Consumable" }), { op: "purchase", kind: "purchase", txn: "77" });
});
Deno.test("REFUND of a transaction is a refund of that transaction id", () => {
  assertEquals(mapNotification({ notificationType: "REFUND" }, { transactionId: "77" }), { op: "purchase", kind: "refund", txn: "77" });
});
