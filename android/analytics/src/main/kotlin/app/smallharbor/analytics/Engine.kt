package app.smallharbor.analytics

import org.json.JSONArray
import org.json.JSONObject
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.TimeZone
import java.util.UUID

/** Persistent key-value storage. Default: SharedPreferences. */
interface AnalyticsStorage {
    fun get(key: String): String?
    fun set(key: String, value: String?)
}

internal interface Scheduler {
    fun execute(r: Runnable)
    fun schedule(delayMs: Long, r: Runnable)
    fun repeat(periodMs: Long, r: Runnable)
}

/** Sends one batch; callback gets the HTTP status, or 0 for a network error. */
internal interface Transport {
    fun post(url: String, body: String, callback: (Int) -> Unit)
}

internal data class DeviceInfo(
    val platform: String? = null,
    val osVersion: String? = null,
    val appVersion: String? = null,
    val deviceModel: String? = null,
    val locale: String? = null,
)

internal class EngineConfig(
    val appKey: String,
    val endpoint: String,
    val debug: Boolean,
    val verbose: Boolean = false,
    val flushIntervalMs: Long = 15_000,
    val batchSize: Int = 20,
    val sessionTimeoutMs: Long = 30 * 60 * 1000,
    val appVersion: String? = null,
    val startOptedOut: Boolean = false,
)

/** All state is touched only on the scheduler thread; every entry point hops onto it. */
internal class Engine(
    private val cfg: EngineConfig,
    private val storage: AnalyticsStorage,
    private val transport: Transport,
    private val scheduler: Scheduler,
    private val clock: () -> Long = System::currentTimeMillis,
    private val device: () -> DeviceInfo,
) {
    companion object {
        const val K_USER = "smallharbor.user"
        const val K_QUEUE = "smallharbor.queue"
        const val K_OPTOUT = "smallharbor.optout"
        const val K_USERPROPS = "smallharbor.userprops"
        const val K_EXTERNAL = "smallharbor.external"
        const val MAX_QUEUE = 1000
        const val MAX_BATCH = 100
    }

    @Volatile var userId: String = ""
        private set
    private var userProps = JSONObject()
    @Volatile private var externalId: String? = null
    private val events = ArrayList<JSONObject>()
    private var optedOut = false
    private var sessionId: String? = null
    private var currentScreen: String? = null
    private var lastActiveAt = 0L
    private var flushing = false
    private var backoffUntil = 0L
    private var persistScheduled = false

    // Read-only context for the Store module (the purchases API lives next to the ingest endpoint).
    val appKey: String get() = cfg.appKey
    val endpoint: String get() = cfg.endpoint
    val isDebug: Boolean get() = cfg.debug
    /** The developer's own account id set by `identify` / `Store.logIn`. */
    val account: String? get() = externalId

    private fun log(msg: () -> String) { if (cfg.verbose) println("[smallharbor] ${msg()}") }

    private fun iso(ms: Long): String =
        SimpleDateFormat("yyyy-MM-dd'T'HH:mm:ss.SSS'Z'", Locale.US).apply { timeZone = TimeZone.getTimeZone("UTC") }.format(Date(ms))

    private fun uuid() = UUID.randomUUID().toString().lowercase(Locale.US)

    // region lifecycle

    fun start(pending: List<() -> Unit> = emptyList()) = scheduler.execute {
        var firstOpen = false
        val saved = storage.get(K_USER)?.let { runCatching { JSONObject(it).getString("id") }.getOrNull() }
        if (saved != null) userId = saved else {
            userId = uuid(); firstOpen = true
            storage.set(K_USER, JSONObject().put("id", userId).put("createdAt", iso(clock())).toString())
        }
        userProps = storage.get(K_USERPROPS)?.let { runCatching { JSONObject(it) }.getOrNull() } ?: JSONObject()
        externalId = externalId ?: storage.get(K_EXTERNAL)
        storage.get(K_QUEUE)?.let { raw ->
            runCatching {
                val arr = JSONArray(raw)
                for (i in 0 until arr.length()) events.add(arr.getJSONObject(i))
            }
        }
        val flag = storage.get(K_OPTOUT)
        optedOut = if (cfg.startOptedOut) flag != "0" else flag == "1"
        log { "ready, user $userId${if (firstOpen) " (new)" else ""}" }

        if (firstOpen) enqueue("first_open")
        newSession()
        enqueue("app_foreground", withSession = true)
        lastActiveAt = clock()
        pending.forEach { it() }
        scheduler.repeat(cfg.flushIntervalMs) { flushLocked() }
        flushLocked()
    }

    fun appDidBecomeActive() = scheduler.execute {
        if (userId.isEmpty()) return@execute
        if (clock() - lastActiveAt > cfg.sessionTimeoutMs) newSession()
        enqueue("app_foreground", withSession = true)
        lastActiveAt = clock()
    }

    fun appDidEnterBackground() = scheduler.execute {
        if (userId.isEmpty()) return@execute
        lastActiveAt = clock()
        enqueue("app_background", withSession = true)
        persistNow()
        flushLocked()
    }

    // endregion

    // region public operations

    fun track(name: String, props: Map<String, Any?>?) {
        if (name.isEmpty()) return
        val ts = clock()
        scheduler.execute { enqueue(name, currentScreen, toJson(props), true, ts) }
    }

    fun screen(name: String, props: Map<String, Any?>?) {
        if (name.isEmpty()) return
        val ts = clock()
        scheduler.execute {
            currentScreen = name
            enqueue("screen_view", name, toJson(props), true, ts)
        }
    }

    fun setUserProperties(props: Map<String, Any?>) = scheduler.execute {
        val j = toJson(props)
        j.keys().forEach { userProps.put(it, j.get(it)) }
        storage.set(K_USERPROPS, userProps.toString())
    }

    /** Blocks (briefly) until everything queued before this call has run, so [userId] is set after `start`. */
    fun sync() {
        val latch = java.util.concurrent.CountDownLatch(1)
        scheduler.execute { latch.countDown() }
        latch.await(2, java.util.concurrent.TimeUnit.SECONDS)
    }

    fun identify(accountId: String, props: Map<String, Any?>?) {
        if (accountId.isEmpty()) return
        scheduler.execute {
            externalId = accountId.take(128)
            storage.set(K_EXTERNAL, externalId)
            if (props != null) {
                val j = toJson(props)
                j.keys().forEach { userProps.put(it, j.get(it)) }
                storage.set(K_USERPROPS, userProps.toString())
            }
        }
    }

    fun flush() = scheduler.execute { flushLocked() }

    fun optOut() = scheduler.execute {
        optedOut = true; events.clear()
        storage.set(K_OPTOUT, "1"); storage.set(K_QUEUE, null)
    }

    fun optIn() = scheduler.execute { optedOut = false; storage.set(K_OPTOUT, "0") }

    fun reset() = scheduler.execute {
        events.clear(); userProps = JSONObject(); externalId = null
        storage.set(K_EXTERNAL, null)
        userId = uuid()
        storage.set(K_USER, JSONObject().put("id", userId).put("createdAt", iso(clock())).toString())
        storage.set(K_USERPROPS, null); storage.set(K_QUEUE, null)
        newSession()
    }

    // endregion

    // region internals (scheduler thread)

    private fun newSession() {
        sessionId = uuid()
        enqueue("session_start", withSession = true)
    }

    private fun toJson(props: Map<String, Any?>?): JSONObject {
        val o = JSONObject()
        props?.forEach { (k, v) ->
            o.put(k, when (v) {
                null -> JSONObject.NULL
                is String, is Boolean, is Int, is Long, is Double, is Float -> v
                is Number -> v.toDouble()
                else -> v.toString()
            })
        }
        return o
    }

    private fun enqueue(name: String, screen: String? = null, props: JSONObject? = null,
                        withSession: Boolean = false, ts: Long? = null) {
        if (optedOut) return
        val e = JSONObject().put("name", name).put("ts", iso(ts ?: clock()))
        if (screen != null) e.put("screen", screen)
        if (withSession && sessionId != null) e.put("sessionId", sessionId)
        if (props != null && props.length() > 0) e.put("props", props)
        events.add(e)
        while (events.size > MAX_QUEUE) events.removeAt(0)
        schedulePersist()
        if (events.size >= cfg.batchSize) flushLocked()
    }

    private fun schedulePersist() {
        if (persistScheduled) return
        persistScheduled = true
        scheduler.schedule(800) { persistScheduled = false; persistNow() }
    }

    private fun persistNow() {
        storage.set(K_QUEUE, JSONArray(events).toString())
    }

    private fun flushLocked() {
        if (userId.isEmpty() || optedOut || flushing || events.isEmpty() || clock() < backoffUntil) return
        flushing = true
        val batch = events.take(MAX_BATCH)
        val d = device()
        val user = JSONObject().put("id", userId).put("props", userProps)
        externalId?.let { user.put("externalId", it) }
        d.platform?.let { user.put("platform", it) }
        d.osVersion?.let { user.put("osVersion", it) }
        (cfg.appVersion ?: d.appVersion)?.let { user.put("appVersion", it) }
        d.deviceModel?.let { user.put("deviceModel", it) }
        d.locale?.let { user.put("locale", it) }
        val body = JSONObject()
            .put("appKey", cfg.appKey)
            .put("environment", if (cfg.debug) "debug" else "release")
            .put("user", user)
            .put("events", JSONArray(batch))
        transport.post(cfg.endpoint, body.toString()) { status ->
            scheduler.execute {
                flushing = false
                val retryable = status == 0 || status >= 500 || status == 429 || status == 408
                when {
                    status in 200..299 -> {
                        repeat(minOf(batch.size, events.size)) { events.removeAt(0) }
                        backoffUntil = 0
                        log { "sent ${batch.size}" }
                        schedulePersist()
                        if (events.isNotEmpty()) flushLocked()
                    }
                    !retryable -> { // permanent rejection (bad key etc): drop instead of looping forever
                        repeat(minOf(batch.size, events.size)) { events.removeAt(0) }
                        log { "dropped batch, status $status" }
                        schedulePersist()
                    }
                    else -> {
                        backoffUntil = clock() + 30_000
                        log { "will retry, status $status" }
                    }
                }
            }
        }
    }

    // endregion
}
