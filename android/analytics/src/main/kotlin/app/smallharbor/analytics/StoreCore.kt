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
        /** An optimistic (offline) grant is trusted for at most this long. */
        const val LOCAL_GRACE_MS = 24L * 3600 * 1000
    }

    private val lock = Any()
    private var snapshot: StoreSnapshot? = null
    private var loaded = false
    private val _updates = MutableStateFlow(Entitlements())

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
    }

    /** Sends a purchase token for server-side validation against Google Play. */
    suspend fun validateGoogle(purchaseToken: String, productId: String, oneTime: Boolean): Entitlements {
        val c = requireContext()
        val body = JSONObject().put("purchaseToken", purchaseToken).put("productId", productId)
        if (oneTime) body.put("productType", "inapp")
        return accept(call("validate", body, c).body, c)
    }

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
        synchronized(lock) { loadLocked(); snapshot = null; storage.set(K_SNAPSHOT, null) }
        _updates.value = Entitlements()
    }

    private fun persistLocked() { snapshot?.let { storage.set(K_SNAPSHOT, it.toJson()) } }
}
