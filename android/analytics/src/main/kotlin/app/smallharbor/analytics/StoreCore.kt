package app.smallharbor.analytics

import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import org.json.JSONObject

/**
 * Everything about purchases that does not need Play Billing: talking to the backend, the on-device cache and the
 * stream of entitlement changes. Kept separate so it can be unit tested on the JVM.
 */
internal class StoreCore(
    private val api: StoreApi,
    private val storage: AnalyticsStorage,
    private val context: () -> StoreContext?,
    private val clock: () -> Long = System::currentTimeMillis,
) {
    companion object {
        const val K_SNAPSHOT = "smallharbor.store.snapshot"
        const val K_OFFERINGS = "smallharbor.store.offerings"
        const val K_CREDITS = "smallharbor.store.credits"
        /** An optimistic (offline) grant is trusted for at most this long. */
        const val LOCAL_GRACE_MS = 24L * 3600 * 1000
    }

    private val lock = Any()
    private var snapshot: StoreSnapshot? = null
    private var loaded = false
    private val _updates = MutableStateFlow(Entitlements())
    private var wallet: WalletCache? = null
    private var walletLoaded = false
    private val _credits = MutableStateFlow<Credits?>(null)

    /** What one validated purchase came back with. */
    class Validated(val entitlements: Entitlements, val granted: Int?, val consumable: Boolean)

    private class WalletCache(val userId: String, val account: String?, val balance: Credits)

    /** Emits the current wallet (null when there is none) and every change. */
    val creditUpdates: StateFlow<Credits?> get() = _credits

    /** Emits the current entitlements and every change (purchase, renewal, expiry, refund, login). */
    val updates: StateFlow<Entitlements> get() = _updates

    private fun loadLocked() {
        if (loaded) return
        loaded = true
        snapshot = StoreSnapshot.fromJson(storage.get(K_SNAPSHOT))
        context()?.let { c -> snapshot?.takeIf { it.isUsable(c.userId, c.account, clock()) }?.let { _updates.value = it.entitlements } }
    }

    /** Entitlements to trust right now: the cached answer, if it belongs to this user and has not outlived the server's deadline. */
    fun current(): Entitlements {
        val c = context() ?: return Entitlements()
        synchronized(lock) {
            loadLocked()
            return snapshot?.takeIf { it.isUsable(c.userId, c.account, clock()) }?.entitlements ?: Entitlements()
        }
    }

    fun isEntitled(key: String) = current().isActive(key, clock())

    val productEntitlements: Map<String, List<String>> get() = synchronized(lock) { loadLocked(); snapshot?.productEntitlements ?: emptyMap() }

    fun cachedOfferings(): String? = storage.get(K_OFFERINGS)
    fun saveOfferings(json: String) = storage.set(K_OFFERINGS, json)

    private fun requireContext() = context() ?: throw StoreException(StoreException.Code.NOT_CONFIGURED)

    private fun fail(r: StoreResponse): StoreException {
        if (r.status == 0 || r.status >= 500 || r.status == 429 || r.status == 408) return StoreException(StoreException.Code.NETWORK)
        val msg = runCatching { JSONObject(r.body).optString("error") }.getOrNull()?.ifEmpty { null }
        return StoreException(StoreException.Code.REJECTED, msg ?: "http_${r.status}")
    }

    private suspend fun call(route: String, body: JSONObject, ctx: StoreContext): StoreResponse {
        val r = api.post(route, body, ctx)
        if (r.status !in 200..299) throw fail(r)
        return r
    }

    suspend fun fetchOfferings(): String = call("offerings", JSONObject(), requireContext()).body

    suspend fun refresh(): Entitlements { val c = requireContext(); return accept(call("entitlements", JSONObject(), c).body, c) }

    suspend fun login(account: String) {
        val c = requireContext().copy(account = account)
        accept(call("login", JSONObject(), c).body, c)
        // The account's wallet may differ from the device's: show the right one (only for apps that use credits).
        if (hasWallet) runCatching { fetchCredits() } else _credits.value = null
    }

    /** Sends a purchase token for server-side validation against Google Play. */
    suspend fun validateGoogle(purchaseToken: String, productId: String, oneTime: Boolean): Entitlements =
        validateGoogleDetailed(purchaseToken, productId, oneTime).entitlements

    /** Like [validateGoogle], and also reports the credits the purchase added and whether the server treats it as a pack. */
    suspend fun validateGoogleDetailed(purchaseToken: String, productId: String, oneTime: Boolean): Validated {
        val c = requireContext()
        val body = JSONObject().put("purchaseToken", purchaseToken).put("productId", productId)
        if (oneTime) body.put("productType", "inapp")
        val raw = call("validate", body, c).body
        val ents = accept(raw, c)
        val o = runCatching { JSONObject(raw) }.getOrNull()
        StoreJson.parseCredits(o?.optJSONObject("credits"))?.let { setWallet(it, c) }
        val granted = if (o != null && o.has("grantedCredits")) o.optInt("grantedCredits") else null
        return Validated(ents, granted, o?.optBoolean("consumable", false) == true)
    }

    // region credits (wallet)

    private fun loadWalletLocked() {
        if (walletLoaded) return
        walletLoaded = true
        wallet = runCatching {
            val o = JSONObject(storage.get(K_CREDITS) ?: return@runCatching null)
            WalletCache(o.getString("userId"), if (o.isNull("account")) null else o.getString("account"), StoreJson.parseCredits(o.getJSONObject("balance"))!!)
        }.getOrNull()
        val c = context()
        _credits.value = wallet?.takeIf { c != null && it.userId == c.userId && it.account == c.account }?.balance
    }

    /** The last known balance for this user, instantly and offline. */
    fun cachedCredits(): Credits? {
        val c = context() ?: return null
        synchronized(lock) {
            loadWalletLocked()
            return wallet?.takeIf { it.userId == c.userId && it.account == c.account }?.balance
        }
    }

    fun canAfford(cost: Int): Boolean = cost >= 0 && (cachedCredits()?.let { it.total >= cost } ?: false)

    private fun setWallet(balance: Credits?, ctx: StoreContext) {
        val now = context()
        if (now?.userId != ctx.userId || now.account != ctx.account) return   // the user changed while the answer was in flight
        synchronized(lock) {
            loadWalletLocked()
            wallet = balance?.let { WalletCache(ctx.userId, ctx.account, it) }
            storage.set(K_CREDITS, wallet?.let {
                JSONObject().put("userId", it.userId).put("account", it.account ?: JSONObject.NULL).put("balance", StoreJson.creditsToJson(it.balance)).toString()
            })
        }
        _credits.value = balance
    }

    /** Fetches the wallet. Null when the app does not use credits. */
    suspend fun fetchCredits(): Credits? {
        val c = requireContext()
        val raw = JSONObject(call("credits", JSONObject(), c).body.ifEmpty { "{}" })
        val balance = if (raw.optBoolean("enabled", false)) StoreJson.parseCredits(raw.optJSONObject("credits")) else null
        setWallet(balance, c)
        return balance
    }

    val hasWallet: Boolean get() = cachedCredits() != null

    // endregion

    private fun accept(raw: String, ctx: StoreContext): Entitlements {
        val o = runCatching { JSONObject(raw) }.getOrNull() ?: throw StoreException(StoreException.Code.NETWORK)
        val ents = runCatching { StoreJson.parseEntitlements(o.getJSONObject("entitlements")) }.getOrNull() ?: throw StoreException(StoreException.Code.NETWORK)
        val until = StoreJson.parseTime(o.optString("cacheUntil")) ?: throw StoreException(StoreException.Code.NETWORK)
        // The server answers for the user in the request; ignore it if the user changed while it was in flight.
        if (context()?.userId != ctx.userId) return Entitlements()
        synchronized(lock) {
            loadLocked()
            snapshot = StoreSnapshot(ctx.userId, ctx.account, ents, until, snapshot?.productEntitlements ?: emptyMap())
            persistLocked()
        }
        _updates.value = ents
        return ents
    }

    fun learn(map: Map<String, List<String>>) {
        if (map.isEmpty()) return
        synchronized(lock) {
            loadLocked()
            val c = context()
            val s = snapshot
            snapshot = when {
                s != null -> s.copy(productEntitlements = s.productEntitlements + map)
                c != null -> StoreSnapshot(c.userId, c.account, Entitlements(), clock(), map)
                else -> null
            }
            persistLocked()
        }
    }

    /**
     * Offline / server unreachable: Google Play already confirmed this purchase on the device, so unlock what the
     * product grants for a short while. The next successful server answer replaces it.
     */
    fun grantLocally(productId: String, expiresAtMillis: Long?): Entitlements {
        val c = context() ?: return Entitlements()
        val ents: Entitlements
        synchronized(lock) {
            loadLocked()
            val keys = snapshot?.productEntitlements?.get(productId) ?: emptyList()
            val all = LinkedHashMap((snapshot?.takeIf { it.userId == c.userId }?.entitlements ?: Entitlements()).all)
            keys.forEach { all[it] = EntitlementInfo(true, productId, expiresAtMillis, willRenew = true, isTrial = false) }
            ents = Entitlements(all)
            val until = minOf(expiresAtMillis ?: Long.MAX_VALUE, clock() + LOCAL_GRACE_MS)
            snapshot = StoreSnapshot(c.userId, c.account, ents, until, snapshot?.productEntitlements ?: emptyMap())
            persistLocked()
        }
        _updates.value = ents
        return ents
    }

    fun clear() {
        synchronized(lock) { loadLocked(); snapshot = null; storage.set(K_SNAPSHOT, null); wallet = null; walletLoaded = true; storage.set(K_CREDITS, null) }
        _updates.value = Entitlements()
        _credits.value = null
    }

    private fun persistLocked() { snapshot?.let { storage.set(K_SNAPSHOT, it.toJson()) } }
}
