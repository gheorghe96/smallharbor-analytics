package app.smallharbor.analytics

import org.json.JSONArray
import org.json.JSONObject
import java.time.OffsetDateTime

internal data class StoreContext(
    val appKey: String,
    /** .../functions/v1/sdk */
    val baseUrl: String,
    val debug: Boolean,
    /** Anonymous device user (also the Play `obfuscatedAccountId`). */
    val userId: String,
    /** The developer's own account id, after logIn. */
    val account: String?,
)

/** One entitlement a user currently has. */
data class EntitlementInfo(
    val isActive: Boolean,
    val productId: String,
    /** Epoch millis when it ends; null = lifetime. */
    val expiresAtMillis: Long?,
    val willRenew: Boolean,
    val isTrial: Boolean,
)

/** All entitlements of the current user, keyed by entitlement key (e.g. "pro"). */
data class Entitlements(val all: Map<String, EntitlementInfo> = emptyMap()) {
    /** Whether [key] is active right now (an entitlement whose end date has passed is not). */
    @JvmOverloads
    fun isActive(key: String, nowMillis: Long = System.currentTimeMillis()): Boolean {
        val e = all[key] ?: return false
        return e.isActive && (e.expiresAtMillis?.let { it > nowMillis } ?: true)
    }
    val activeKeys: List<String> get() = all.keys.filter { isActive(it) }.sorted()
}

enum class PackageKind(internal val wire: String) {
    WEEKLY("weekly"), MONTHLY("monthly"), TWO_MONTH("two_month"), THREE_MONTH("three_month"),
    SIX_MONTH("six_month"), ANNUAL("annual"), LIFETIME("lifetime"), CUSTOM("custom");
    companion object { internal fun of(wire: String) = entries.firstOrNull { it.wire == wire } ?: CUSTOM }
}

/** A user's credit wallet. Spent in this order: subscription, extra, bonus. */
data class Credits(
    /** Credits from the active subscription. They end with it. */
    val subscription: Int,
    /** Credits from bought packs. They do not expire. */
    val extra: Int,
    /** Credits you gave (promotions, support). */
    val bonus: Int,
    val total: Int,
    /** Epoch millis when the subscription credits end, if they do. */
    val nextExpiryMillis: Long? = null,
)

/** The result of buying a credit pack with [Store.purchasePack]. */
sealed class PackOutcome {
    /**
     * Paid. [granted] is what the purchase added and [balance] the wallet afterwards. [creditsPending] means the backend
     * could not be reached: the credits are added the next time the app starts online (each purchase counts once).
     */
    data class Success(val granted: Int, val balance: Credits?, val creditsPending: Boolean) : PackOutcome()
    object Cancelled : PackOutcome()
    /** Waiting for approval or a delayed payment method. The credits arrive later; `Store.creditUpdates` reports them. */
    object Pending : PackOutcome()
}

sealed class Outcome {
    data class Success(
        val entitlements: Entitlements,
        /** The wallet after the purchase, when the app uses credits. */
        val credits: Credits? = null,
        /** Credits this purchase added; 0 while they are pending. Null for a package that gives none. */
        val grantedCredits: Int? = null,
        val creditsPending: Boolean = false,
    ) : Outcome()
    object Cancelled : Outcome()
    /** Waiting for approval or a delayed payment method. The entitlement arrives through `Store.entitlementUpdates`. */
    object Pending : Outcome()
}

class StoreException(val code: Code, message: String? = null) : Exception(message ?: code.name) {
    enum class Code {
        NOT_CONFIGURED,        // call Analytics.configure first
        NO_PRODUCT,            // Google Play does not know this product id
        NETWORK,
        REJECTED,              // the server refused the purchase (wrong app, invalid token, ...)
        BILLING_UNAVAILABLE,   // Play Billing / Google Play not available on this device
        UNVERIFIED,
        NOT_ACTIVE,            // the store accepted the purchase but the package's entitlement is not active
    }
}

// region wire format and cache

internal class PackageWire(
    val id: String, val kind: String, val appleProductId: String?, val googleProductId: String?, val entitlements: List<String>,
    val credits: Int = 0, val consumable: Boolean = false,
)
internal class OfferingWire(val key: String, val packages: List<PackageWire>)
internal class OfferingsWire(val current: OfferingWire?, val all: List<OfferingWire>)

internal object StoreJson {
    /** Postgres may emit microseconds and `+00:00`; java.time copes with both. */
    fun parseTime(s: String?): Long? = s?.let { runCatching { OffsetDateTime.parse(it).toInstant().toEpochMilli() }.getOrNull() }

    private fun JSONObject.str(k: String): String? = if (isNull(k)) null else optString(k).ifEmpty { null }

    fun parseEntitlements(o: JSONObject): Entitlements {
        val out = LinkedHashMap<String, EntitlementInfo>()
        for (k in o.keys()) {
            val e = o.getJSONObject(k)
            out[k] = EntitlementInfo(
                isActive = e.optBoolean("active", true), productId = e.optString("productId"),
                expiresAtMillis = parseTime(e.str("expiresAt")), willRenew = e.optBoolean("willRenew", false), isTrial = e.optBoolean("isTrial", false),
            )
        }
        return Entitlements(out)
    }

    fun entitlementsToJson(e: Entitlements): JSONObject = JSONObject().also { o ->
        e.all.forEach { (k, v) ->
            o.put(k, JSONObject().put("active", v.isActive).put("productId", v.productId)
                .put("expiresAt", v.expiresAtMillis?.let { java.time.Instant.ofEpochMilli(it).toString() } ?: JSONObject.NULL)
                .put("willRenew", v.willRenew).put("isTrial", v.isTrial))
        }
    }

    private fun parseOffering(o: JSONObject): OfferingWire = OfferingWire(o.getString("key"), (o.optJSONArray("packages") ?: JSONArray()).let { a ->
        (0 until a.length()).map { i ->
            val p = a.getJSONObject(i)
            PackageWire(p.getString("id"), p.getString("kind"), p.str("appleProductId"), p.str("googleProductId"),
                (p.optJSONArray("entitlements") ?: JSONArray()).let { x -> (0 until x.length()).map { x.getString(it) } },
                p.optInt("credits", 0), p.optBoolean("consumable", false))
        }
    })

    fun parseCredits(o: JSONObject?): Credits? {
        if (o == null || !o.has("total")) return null
        return Credits(o.optInt("subscription"), o.optInt("extra"), o.optInt("bonus"), o.getInt("total"), parseTime(o.str("nextExpiry")))
    }

    fun creditsToJson(c: Credits): JSONObject = JSONObject().put("subscription", c.subscription).put("extra", c.extra).put("bonus", c.bonus)
        .put("total", c.total).put("nextExpiry", c.nextExpiryMillis?.let { java.time.Instant.ofEpochMilli(it).toString() } ?: JSONObject.NULL)

    fun parseOfferings(o: JSONObject): OfferingsWire {
        val all = (o.optJSONArray("offerings") ?: JSONArray()).let { a -> (0 until a.length()).map { parseOffering(a.getJSONObject(it)) } }.toMutableList()
        val cur = if (o.isNull("current")) null else parseOffering(o.getJSONObject("current"))
        if (cur != null && all.none { it.key == cur.key }) all.add(cur)
        return OfferingsWire(cur, all)
    }
}

/** What the device remembers between launches, so `isEntitled` answers instantly and offline. */
internal data class StoreSnapshot(
    val userId: String,
    val account: String?,
    val entitlements: Entitlements,
    val cacheUntilMillis: Long,
    /** product id -> entitlement keys, learned from offerings, to work out what a purchase unlocks offline. */
    val productEntitlements: Map<String, List<String>> = emptyMap(),
) {
    /** Trusted only while it belongs to this user and has not outlived the server's deadline. */
    fun isUsable(userId: String, account: String?, now: Long) = this.userId == userId && this.account == account && now < cacheUntilMillis

    fun toJson(): String = JSONObject()
        .put("userId", userId).put("account", account ?: JSONObject.NULL)
        .put("entitlements", StoreJson.entitlementsToJson(entitlements)).put("cacheUntil", cacheUntilMillis)
        .put("products", JSONObject().also { o -> productEntitlements.forEach { (k, v) -> o.put(k, JSONArray(v)) } }).toString()

    companion object {
        fun fromJson(s: String?): StoreSnapshot? = runCatching {
            val o = JSONObject(s ?: return null)
            val prods = o.optJSONObject("products") ?: JSONObject()
            StoreSnapshot(
                userId = o.getString("userId"), account = if (o.isNull("account")) null else o.getString("account"),
                entitlements = StoreJson.parseEntitlements(o.getJSONObject("entitlements")), cacheUntilMillis = o.getLong("cacheUntil"),
                productEntitlements = prods.keys().asSequence().associateWith { k -> prods.getJSONArray(k).let { a -> (0 until a.length()).map { a.getString(it) } } },
            )
        }.getOrNull()
    }
}

// endregion
