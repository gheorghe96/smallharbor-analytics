package app.smallharbor.analytics

/**
 * A money event. Amounts are in the purchase currency (e.g. 29.99 + "EUR"); the dashboard converts to approximate USD.
 *
 * @param productId store product id, e.g. "pro_yearly".
 * @param amount price paid in [currency]; 0 for a free trial. For Play Billing, `priceAmountMicros / 1_000_000.0`.
 * @param currency ISO 4217 code, e.g. "USD".
 * @param transactionId store order id / purchase token. Strongly recommended: the same transaction is never counted twice.
 * @param period "week" | "month" | "year" | "lifetime" | "consumable" or your own label.
 * @param extra extra properties kept on the event.
 */
data class PurchaseInfo @JvmOverloads constructor(
    val productId: String,
    val amount: Double = 0.0,
    val currency: String = "USD",
    val transactionId: String? = null,
    val period: String? = null,
    val extra: Map<String, Any?> = emptyMap(),
) {
    internal fun toProperties(): Map<String, Any?> = extra + mapOf(
        "productId" to productId,
        "amount" to amount,
        "currency" to currency,
        "transactionId" to transactionId,
        "period" to period,
    ).filterValues { it != null }
}
