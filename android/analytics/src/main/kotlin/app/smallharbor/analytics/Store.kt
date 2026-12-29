package app.smallharbor.analytics

import android.app.Activity
import android.app.Application
import android.content.Context
import com.android.billingclient.api.AcknowledgePurchaseParams
import com.android.billingclient.api.BillingClient
import com.android.billingclient.api.BillingClient.BillingResponseCode
import com.android.billingclient.api.BillingClient.ProductType
import com.android.billingclient.api.BillingClientStateListener
import com.android.billingclient.api.BillingFlowParams
import com.android.billingclient.api.BillingResult
import com.android.billingclient.api.ConsumeParams
import com.android.billingclient.api.consumePurchase
import com.android.billingclient.api.PendingPurchasesParams
import com.android.billingclient.api.ProductDetails
import com.android.billingclient.api.Purchase
import com.android.billingclient.api.QueryProductDetailsParams
import com.android.billingclient.api.QueryPurchasesParams
import com.android.billingclient.api.acknowledgePurchase
import com.android.billingclient.api.queryProductDetails
import com.android.billingclient.api.queryPurchasesAsync
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withTimeoutOrNull
import kotlin.coroutines.resume

/** A purchasable slot of an offering, with the live Play product (price, title, period) attached. */
class Package internal constructor(
    val id: String,
    val kind: PackageKind,
    val productDetails: ProductDetails,
    /** Entitlement keys this package unlocks. */
    val entitlements: List<String>,
    internal val googleProductId: String,
    internal val offerToken: String?,
    /** Credits one purchase adds (a pack, or each paid period of a subscription); 0 when it gives none. */
    val credits: Int = 0,
    /** A credit pack: a one-time purchase that can be bought again and again. */
    val isConsumable: Boolean = false,
) {
    /** The recurring (or one-time) price as Google formats it for this user, e.g. "$29.99". */
    val priceText: String?
        get() = productDetails.oneTimePurchaseOfferDetails?.formattedPrice
            ?: productDetails.subscriptionOfferDetails?.firstOrNull { it.offerToken == offerToken }?.pricingPhases?.pricingPhaseList?.lastOrNull()?.formattedPrice
}

class Offering(val key: String, val packages: List<Package>) {
    fun packageOf(kind: PackageKind): Package? = packages.firstOrNull { it.kind == kind }
}

class Offerings(val current: Offering?, val all: Map<String, Offering>)

/**
 * Smallharbor Purchases for Android: offerings, purchases and entitlements ("is this user pro?").
 *
 *     // Application.onCreate(), right after Analytics.configure(...)
 *     Store.start(this)
 *
 *     val offerings = Store.offerings()
 *     val outcome = Store.purchase(activity, offerings.current!!.packageOf(PackageKind.ANNUAL)!!)
 *     if (Store.isEntitled("pro")) { ... }
 *
 * Google product ids in the dashboard: a subscription is "<productId>:<basePlanId>" (e.g. "pro:monthly"),
 * a one-time (lifetime) product is just its product id.
 */
object Store {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Default)
    private val core by lazy { StoreCore(HttpStoreApi(), requireNotNull(storage) { "Store.start(context) first" }, { Analytics.storeContext() }) }
    private var storage: AnalyticsStorage? = null
    private var billing: BillingClient? = null
    private var appContext: Context? = null
    private val validating = Mutex()
    private val seen = HashSet<String>()
    @Volatile private var inFlight: CompletableDeferred<Outcome>? = null
    @Volatile private var inFlightPackage: Package? = null

    /**
     * Starts listening for purchases and keeps entitlements fresh. Call once in `Application.onCreate()`, after
     * `Analytics.configure`. Validates what the user already owns with the backend (existing subscribers, new devices).
     */
    @JvmStatic
    fun start(context: Context) {
        synchronized(this) {
            if (appContext != null) return
            appContext = context.applicationContext
            storage = SharedPreferencesStorage(context.applicationContext)
        }
        syncWithRetry()
        // Back in the foreground (e.g. after being offline): sync again if the last attempt failed or is older than a minute.
        (context.applicationContext as? Application)?.registerActivityLifecycleCallbacks(object : Application.ActivityLifecycleCallbacks {
            private var visible = 0
            override fun onActivityStarted(activity: Activity) {
                if (visible++ == 0 && System.currentTimeMillis() - lastSyncOk > 60_000) syncWithRetry()
            }
            override fun onActivityStopped(activity: Activity) { if (visible > 0) visible-- }
            override fun onActivityCreated(activity: Activity, savedInstanceState: android.os.Bundle?) {}
            override fun onActivityResumed(activity: Activity) {}
            override fun onActivityPaused(activity: Activity) {}
            override fun onActivitySaveInstanceState(activity: Activity, outState: android.os.Bundle) {}
            override fun onActivityDestroyed(activity: Activity) {}
        })
    }

    private val syncing = java.util.concurrent.atomic.AtomicBoolean(false)
    @Volatile private var lastSyncOk = 0L

    /**
     * Validates what the user owns and refreshes entitlements. If Google Play Billing or the backend is unreachable
     * (offline at launch), tries again after 5 s, 10 s, 20 s ... up to six attempts. Only one run at a time.
     */
    private fun syncWithRetry() {
        if (!syncing.compareAndSet(false, true)) return
        scope.launch {
            try {
                var wait = 5_000L
                repeat(6) {
                    val ok = runCatching { validateOwned(track = null); refresh(); true }.getOrDefault(false)
                    if (ok) { lastSyncOk = System.currentTimeMillis(); return@launch }
                    delay(wait)
                    wait = minOf(wait * 2, 60_000L)
                }
            } finally { syncing.set(false) }
        }
    }

    /** The offerings configured in the dashboard, with live prices from Google Play. */
    suspend fun offerings(): Offerings {
        val c = core
        val raw = try { c.fetchOfferings().also { c.saveOfferings(it) } } catch (e: StoreException) {
            if (e.code != StoreException.Code.NETWORK) throw e
            c.cachedOfferings() ?: throw e
        }
        val wire = runCatching { StoreJson.parseOfferings(org.json.JSONObject(raw)) }.getOrNull() ?: throw StoreException(StoreException.Code.NETWORK)

        val all = wire.all
        val ids = all.flatMap { o -> o.packages.mapNotNull { it.googleProductId } }.toSet()
        val subs = ids.filter { ':' in it }.map { it.substringBefore(':') }.toSet()
        val inapp = ids.filter { ':' !in it }.toSet()
        val details = HashMap<String, ProductDetails>()
        for ((type, list) in listOf(ProductType.SUBS to subs, ProductType.INAPP to inapp)) {
            if (list.isEmpty()) continue
            val res = client().queryProductDetails(QueryProductDetailsParams.newBuilder().setProductList(list.map {
                QueryProductDetailsParams.Product.newBuilder().setProductId(it).setProductType(type).build()
            }).build())
            if (res.billingResult.responseCode != BillingResponseCode.OK) throw StoreException(StoreException.Code.BILLING_UNAVAILABLE, res.billingResult.debugMessage)
            res.productDetailsList?.forEach { details[(if (type == ProductType.SUBS) "s:" else "i:") + it.productId] = it }
        }

        val learned = HashMap<String, List<String>>()
        fun build(o: OfferingWire) = Offering(o.key, o.packages.mapNotNull { p ->
            val gid = p.googleProductId ?: return@mapNotNull null
            val sub = ':' in gid
            val d = details[(if (sub) "s:" else "i:") + gid.substringBefore(':')] ?: return@mapNotNull null
            val token = if (sub) {
                val plan = gid.substringAfter(':')
                // The base plan's own offer (no promotional offer id): the user pays the plan's regular price.
                (d.subscriptionOfferDetails?.firstOrNull { it.basePlanId == plan && it.offerId == null }
                    ?: d.subscriptionOfferDetails?.firstOrNull { it.basePlanId == plan })?.offerToken ?: return@mapNotNull null
            } else null
            learned[gid] = p.entitlements
            Package(p.id, PackageKind.of(p.kind), d, p.entitlements, gid, token, p.credits, p.consumable)
        })
        val built = all.map(::build)
        c.learn(learned)
        return Offerings(wire.current?.let(::build), built.associateBy { it.key })
    }

    /**
     * Buys a package: Play Billing flow, then server-side validation, then acknowledge.
     * Also reports `purchase_started`, `purchase_completed` and `purchase_cancelled` to analytics.
     */
    suspend fun purchase(activity: Activity, pkg: Package): Outcome {
        val ctx = Analytics.storeContext() ?: throw StoreException(StoreException.Code.NOT_CONFIGURED)
        val props = mapOf("productId" to pkg.googleProductId, "package" to pkg.kind.wire)
        Analytics.track("purchase_started", props)

        val deferred = CompletableDeferred<Outcome>()
        inFlight = deferred; inFlightPackage = pkg
        val params = BillingFlowParams.newBuilder()
            .setProductDetailsParamsList(listOf(BillingFlowParams.ProductDetailsParams.newBuilder().setProductDetails(pkg.productDetails).apply { pkg.offerToken?.let { setOfferToken(it) } }.build()))
            .setObfuscatedAccountId(ctx.userId)
            .build()
        val launch = client().launchBillingFlow(activity, params)
        if (launch.responseCode != BillingResponseCode.OK) {
            inFlight = null; inFlightPackage = null
            throw StoreException(StoreException.Code.BILLING_UNAVAILABLE, launch.debugMessage)
        }
        return try { deferred.await() } finally { inFlight = null; inFlightPackage = null }
    }

    /**
     * Buys a credit pack. The pack is consumed (so it can be bought again) only after the backend confirmed the grant.
     * If the backend is unreachable right after payment you get `creditsPending = true`: the purchase stays unconsumed
     * and its credits are added the next time the app starts online. Each purchase is counted once.
     */
    suspend fun purchasePack(activity: Activity, pack: Package): PackOutcome = when (val o = purchase(activity, pack)) {
        is Outcome.Success -> PackOutcome.Success(o.grantedCredits ?: 0, o.credits ?: core.cachedCredits(), o.creditsPending)
        Outcome.Cancelled -> PackOutcome.Cancelled
        Outcome.Pending -> PackOutcome.Pending
    }

    /**
     * The user's credit wallet from the backend, or null when this app does not use credits. If the backend is
     * unreachable it returns the last known balance. Credits are optional: subscription-only apps never call this.
     */
    suspend fun credits(): Credits? = try {
        core.fetchCredits()
    } catch (e: StoreException) {
        if (e.code == StoreException.Code.NETWORK) core.cachedCredits() else throw e
    }

    /** The last known credit wallet, instantly and offline (null until [credits] or a purchase has fetched it). */
    val cachedCredits: Credits? get() = core.cachedCredits()

    /**
     * Whether the last known balance covers [cost]: for showing or disabling a "Generate" button. Advisory only: the real
     * check and the charge happen on your backend with a server key, never in the app.
     */
    @JvmStatic fun canAfford(cost: Int): Boolean = core.canAfford(cost)

    /** Emits the current wallet immediately (null when there is none) and again on every change. */
    val creditUpdates: Flow<Credits?> get() = core.creditUpdates

    /** Re-validates what the user already owns on Google Play (new phone, reinstall), then refreshes entitlements. */
    suspend fun restore(): Entitlements {
        validateOwned(track = null, force = true)
        return refresh()
    }

    /**
     * Asks the backend for the current entitlements. If the backend is unreachable and the cached answer has run out,
     * what Google Play itself says the user owns keeps a paying user unlocked for up to a day.
     */
    suspend fun refresh(): Entitlements = try {
        core.refresh()
    } catch (e: StoreException) {
        if (e.code == StoreException.Code.NETWORK) localFallback() ?: throw e else throw e
    }

    /** Links this device to your own account id, so purchases follow the account across devices. */
    suspend fun logIn(accountId: String) {
        Analytics.identify(accountId)
        core.login(accountId)
    }

    /** Forgets the account and starts a fresh anonymous user (also resets analytics identity). */
    fun logOut() {
        core.clear()
        synchronized(seen) { seen.clear() }
        Analytics.reset()
    }

    /** Whether the user has this entitlement right now. Instant and offline-safe: answers from the cache. */
    @JvmStatic fun isEntitled(key: String): Boolean = core.isEntitled(key)

    /** The cached entitlements (empty until the first server answer, or once the cache has run out). */
    val entitlements: Entitlements get() = core.current()

    /** Emits the current entitlements immediately and again on every change. */
    val entitlementUpdates: Flow<Entitlements> get() = core.updates

    // region billing

    private val connectLock = Mutex()

    private suspend fun client(): BillingClient {
        val ctx = appContext ?: throw StoreException(StoreException.Code.NOT_CONFIGURED, "Store.start(context) first")
        connectLock.withLock {
            val c = billing ?: BillingClient.newBuilder(ctx)
                .setListener { result, purchases -> scope.launch { onPurchasesUpdated(result, purchases.orEmpty()) } }
                .enablePendingPurchases(PendingPurchasesParams.newBuilder().enableOneTimeProducts().enablePrepaidPlans().build())
                .enableAutoServiceReconnection()
                .build().also { billing = it }
            if (!c.isReady) {
                val ok = withTimeoutOrNull(15_000) {
                    suspendCancellableCoroutine<Boolean> { cont ->
                        c.startConnection(object : BillingClientStateListener {
                            override fun onBillingSetupFinished(result: BillingResult) { if (cont.isActive) cont.resume(result.responseCode == BillingResponseCode.OK) }
                            override fun onBillingServiceDisconnected() {}
                        })
                    }
                }
                if (ok != true) throw StoreException(StoreException.Code.BILLING_UNAVAILABLE, "Google Play Billing is not available")
            }
            return c
        }
    }

    private suspend fun onPurchasesUpdated(result: BillingResult, purchases: List<Purchase>) {
        val waiting = inFlight
        val pkg = inFlightPackage
        when (result.responseCode) {
            BillingResponseCode.OK -> {
                val pending = purchases.any { it.purchaseState == Purchase.PurchaseState.PENDING }
                val outcome = runCatching {
                    val owned = validateOwnedDetailed(track = pkg)
                    val ents = owned.entitlements
                    if (purchases.isNotEmpty() && purchases.all { it.purchaseState == Purchase.PurchaseState.PENDING }) Outcome.Pending else if (pkg != null && pkg.entitlements.isNotEmpty() && pkg.entitlements.none { ents.isActive(it) }) {
                        Analytics.track("purchase_failed", mapOf("productId" to pkg.googleProductId, "reason" to "not_active"))
                        throw StoreException(StoreException.Code.NOT_ACTIVE)
                    } else Outcome.Success(ents, core.cachedCredits(), owned.granted)
                }.getOrElse { e ->
                    // Paid and confirmed by Google, but the backend is unreachable: unlock now; validateOwned retries on the next launch.
                    // Credits only ever come from the server, so a pack stays unconsumed and reports them as pending.
                    if (e is StoreException && e.code == StoreException.Code.NETWORK && pkg != null && !pending) {
                        if (pkg.isConsumable) Outcome.Success(core.current(), core.cachedCredits(), 0, creditsPending = true)
                        else Outcome.Success(core.grantLocally(pkg.googleProductId, null))
                    } else { waiting?.completeExceptionally(e); return }
                }
                if (outcome is Outcome.Success && pkg != null) Analytics.track("purchase_completed", mapOf("productId" to pkg.googleProductId, "package" to pkg.kind.wire))
                waiting?.complete(outcome)
            }
            BillingResponseCode.USER_CANCELED -> {
                if (pkg != null) Analytics.track("purchase_cancelled", mapOf("productId" to pkg.googleProductId, "package" to pkg.kind.wire))
                waiting?.complete(Outcome.Cancelled)
            }
            BillingResponseCode.ITEM_ALREADY_OWNED -> {
                val ents = runCatching { validateOwned(track = null, force = true) }.getOrNull()
                waiting?.complete(if (ents != null) Outcome.Success(ents) else Outcome.Cancelled)
            }
            else -> waiting?.completeExceptionally(StoreException(StoreException.Code.BILLING_UNAVAILABLE, result.debugMessage))
        }
    }

    /** Validates every purchase the user owns with the backend and acknowledges it; returns the resulting entitlements. */
    private suspend fun validateOwned(track: Package?, force: Boolean = false): Entitlements = validateOwnedDetailed(track, force).entitlements

    private class Owned(val entitlements: Entitlements, val granted: Int?)

    private suspend fun validateOwnedDetailed(track: Package?, force: Boolean = false): Owned = validating.withLock {
        var granted: Int? = null
        val c = client()
        val ctx = Analytics.storeContext() ?: throw StoreException(StoreException.Code.NOT_CONFIGURED)
        var last: Entitlements? = null
        for (type in listOf(ProductType.SUBS, ProductType.INAPP)) {
            val res = c.queryPurchasesAsync(QueryPurchasesParams.newBuilder().setProductType(type).build())
            if (res.billingResult.responseCode != BillingResponseCode.OK) continue
            for (p in res.purchasesList) {
                if (p.purchaseState != Purchase.PurchaseState.PURCHASED) continue
                val key = "${ctx.userId}:${p.purchaseToken}"
                if (!force && synchronized(seen) { key in seen }) continue
                val v = core.validateGoogleDetailed(p.purchaseToken, p.products.first(), oneTime = type == ProductType.INAPP)
                last = v.entitlements
                val tracked = track != null && p.products.firstOrNull() == track.googleProductId.substringBefore(':')
                if (tracked) granted = (granted ?: 0) + (v.granted ?: 0)
                if (type == ProductType.INAPP && (v.consumable || (tracked && track!!.isConsumable))) {
                    // A credit pack: consumed only now, after the server confirmed the grant, so it can be bought again.
                    // If this fails the purchase stays owned and is validated again (the server counts it once) and retried.
                    val r = c.consumePurchase(ConsumeParams.newBuilder().setPurchaseToken(p.purchaseToken).build())
                    if (r.billingResult.responseCode != BillingResponseCode.OK) continue
                } else if (!p.isAcknowledged) c.acknowledgePurchase(AcknowledgePurchaseParams.newBuilder().setPurchaseToken(p.purchaseToken).build())
                synchronized(seen) { seen.add(key) }
                if (tracked) report(p, track!!, type)
            }
        }
        Owned(last ?: core.refresh(), granted)
    }

    /** Revenue for a purchase made through [Store.purchase]; de-duplicated with the Play notifications by order id. */
    private fun report(p: Purchase, pkg: Package, type: String) {
        val d = pkg.productDetails
        val phases = d.subscriptionOfferDetails?.firstOrNull { it.offerToken == pkg.offerToken }?.pricingPhases?.pricingPhaseList
        val first = phases?.firstOrNull()
        val paid = phases?.lastOrNull() ?: first
        val amountMicros = d.oneTimePurchaseOfferDetails?.priceAmountMicros ?: paid?.priceAmountMicros ?: 0L
        val currency = d.oneTimePurchaseOfferDetails?.priceCurrencyCode ?: paid?.priceCurrencyCode ?: "USD"
        val free = type == ProductType.SUBS && first != null && first.priceAmountMicros == 0L
        val info = PurchaseInfo(
            productId = pkg.googleProductId, amount = if (free) 0.0 else amountMicros / 1_000_000.0, currency = currency,
            transactionId = p.orderId, period = if (type == ProductType.INAPP) (if (pkg.isConsumable) "consumable" else "lifetime") else null,
            originalTransactionId = p.purchaseToken.take(128),
        )
        if (free) Analytics.trialStarted(info) else Analytics.purchase(info)
    }

    private suspend fun localFallback(): Entitlements? {
        val map = core.productEntitlements
        if (map.isEmpty()) return null
        var granted: Entitlements? = null
        val c = runCatching { client() }.getOrNull() ?: return null
        for (type in listOf(ProductType.SUBS, ProductType.INAPP)) {
            val res = c.queryPurchasesAsync(QueryPurchasesParams.newBuilder().setProductType(type).build())
            if (res.billingResult.responseCode != BillingResponseCode.OK) continue
            for (p in res.purchasesList) {
                if (p.purchaseState != Purchase.PurchaseState.PURCHASED) continue
                val id = p.products.firstOrNull() ?: continue
                val catalogId = map.keys.firstOrNull { it == id || it.substringBefore(':') == id } ?: continue
                granted = core.grantLocally(catalogId, null)
            }
        }
        return granted
    }

    // endregion
}
