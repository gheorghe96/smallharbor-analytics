package app.smallharbor.analytics

import android.app.Application
import android.content.Context

/**
 * Smallharbor Analytics for native Android apps.
 *
 *     // Application.onCreate()
 *     Analytics.configure(this, appKey = "shk_...", endpoint = "https://<project>.supabase.co/functions/v1/ingest")
 *
 *     Analytics.screen("onboarding_1")
 *     Analytics.track("event_created", mapOf("sport" to "football", "players" to 10))
 */
object Analytics {
    private val lock = Any()
    private var engine: Engine? = null
    private var started = false
    private val pending = ArrayList<(Engine) -> Unit>()

    /**
     * Call once in `Application.onCreate()`.
     *
     * @param debug true tags this build's users/events "debug" (separate Debug view in the dashboard).
     *   Defaults to whether the app is debuggable.
     * @param autoTrackScreens record a screen view for every Activity that resumes (its class name).
     */
    @JvmStatic
    @JvmOverloads
    fun configure(
        context: Context,
        appKey: String,
        endpoint: String,
        debug: Boolean? = null,
        verbose: Boolean = false,
        appVersion: String? = null,
        flushIntervalSeconds: Long = 15,
        batchSize: Int = 20,
        autoTrackScreens: Boolean = false,
        startOptedOut: Boolean = false,
    ) {
        val app = context.applicationContext
        val config = EngineConfig(
            appKey = appKey, endpoint = endpoint, debug = debug ?: isDebuggable(app), verbose = verbose,
            flushIntervalMs = flushIntervalSeconds * 1000, batchSize = batchSize.coerceIn(1, Engine.MAX_BATCH),
            appVersion = appVersion, startOptedOut = startOptedOut,
        )
        val e = Engine(config, SharedPreferencesStorage(app), HttpTransport(), ThreadScheduler(), device = deviceInfo(app))
        val replay: List<(Engine) -> Unit>
        synchronized(lock) {
            if (started) return
            started = true
            engine = e
            replay = ArrayList(pending); pending.clear()
        }
        e.start(replay.map { op -> { op(e) } })
        (app as? Application)?.registerActivityLifecycleCallbacks(LifecycleBinder(e, autoTrackScreens))
    }

    /** Track a custom event: `Analytics.track("purchase_completed", mapOf("plan" to "annual"))`. */
    @JvmStatic @JvmOverloads
    fun track(name: String, properties: Map<String, Any?>? = null) = run { it.track(name, properties) }

    /** Track a screen view: `Analytics.screen("paywall")`. */
    @JvmStatic @JvmOverloads
    fun screen(name: String, properties: Map<String, Any?>? = null) = run { it.screen(name, properties) }

    /** Link this device's anonymous user to your own account id (e.g. after sign-in). Persisted until [reset]. */
    @JvmStatic @JvmOverloads
    fun identify(accountId: String, properties: Map<String, Any?>? = null) = run { it.identify(accountId, properties) }

    /** First or one-time purchase (also consumables and lifetime unlocks). */
    @JvmStatic fun purchase(info: PurchaseInfo) = run { it.track("purchase", info.toProperties()) }
    /** Subscription renewal. */
    @JvmStatic fun renewal(info: PurchaseInfo) = run { it.track("renewal", info.toProperties()) }
    /** Free trial started. A later purchase or renewal by the same user counts as a trial conversion. */
    @JvmStatic fun trialStarted(info: PurchaseInfo) = run { it.track("trial_started", info.toProperties()) }
    /** Refund (subtracts from revenue). */
    @JvmStatic fun refund(info: PurchaseInfo) = run { it.track("refund", info.toProperties()) }
    /** Subscription cancelled (auto-renew turned off). Counts as zero revenue. */
    @JvmStatic fun cancelSubscription(info: PurchaseInfo) = run { it.track("cancel", info.toProperties()) }
    /** Marks a subscription expired right away (the app saw the store report it as ended). Safe to repeat. */
    @JvmStatic fun subscriptionExpired(info: PurchaseInfo) = run { it.track("subscription_expired", info.toProperties()) }
    /** Refreshes the subscription row without counting revenue (existing subscriber seen on first install of the SDK). */
    @JvmStatic @JvmOverloads fun subscriptionSync(info: PurchaseInfo, startedAtMillis: Long? = null) =
        run { it.track("subscription_sync", info.toProperties() + (startedAtMillis?.let { m -> mapOf("startedAt" to iso(m)) } ?: emptyMap())) }

    /** Attach properties to the user profile (merged and persisted). */
    @JvmStatic
    fun setUserProperties(properties: Map<String, Any?>) = run { it.setUserProperties(properties) }

    /** Send queued events now. */
    @JvmStatic fun flush() = run { it.flush() }

    /** Stop collecting and delete queued events (consent screens, settings toggle). */
    @JvmStatic fun optOut() = run { it.optOut() }
    @JvmStatic fun optIn() = run { it.optIn() }

    /** Forget this user and start fresh with a new anonymous ID. */
    @JvmStatic fun reset() = run { it.reset() }

    /** The anonymous user ID (null before `configure`). */
    @JvmStatic
    val userId: String?
        get() = synchronized(lock) { engine }?.let { e -> if (e.userId.isEmpty()) e.sync(); e.userId }?.takeIf { it.isNotEmpty() }

    /** What the Store module needs to talk to the backend; null before `configure`. */
    internal fun storeContext(): StoreContext? {
        val e = synchronized(lock) { engine } ?: return null
        if (e.userId.isEmpty()) e.sync()
        val id = e.userId.takeIf { it.isNotEmpty() } ?: return null
        val base = e.endpoint.substringBeforeLast('/', "").ifEmpty { return null } + "/sdk"
        return StoreContext(appKey = e.appKey, baseUrl = base, debug = e.isDebug, userId = id, account = e.account)
    }

    private fun run(op: (Engine) -> Unit) {
        val e: Engine?
        synchronized(lock) {
            e = engine
            if (e == null && pending.size < 100) pending.add(op) // before configure(): replayed afterwards
        }
        if (e != null) op(e)
    }
}
