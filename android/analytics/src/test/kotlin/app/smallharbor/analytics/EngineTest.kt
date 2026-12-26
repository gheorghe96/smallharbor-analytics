package app.smallharbor.analytics

import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test

private class MemStorage : AnalyticsStorage {
    val m = HashMap<String, String>()
    override fun get(key: String) = m[key]
    override fun set(key: String, value: String?) { if (value == null) m.remove(key) else m[key] = value }
}

/** Runs everything inline; delayed/repeating tasks are ignored (tests flush explicitly). */
private class InlineScheduler : Scheduler {
    override fun execute(r: Runnable) = r.run()
    override fun schedule(delayMs: Long, r: Runnable) {}
    override fun repeat(periodMs: Long, r: Runnable) {}
}

private class MockTransport : Transport {
    val bodies = ArrayList<JSONObject>()
    val statuses = ArrayDeque<Int>()
    override fun post(url: String, body: String, callback: (Int) -> Unit) {
        bodies.add(JSONObject(body))
        callback(if (statuses.isEmpty()) 200 else statuses.removeFirst())
    }
    val names get() = bodies.flatMap { b -> (0 until b.getJSONArray("events").length()).map { b.getJSONArray("events").getJSONObject(it).getString("name") } }
}

class EngineTest {
    private val key = "shk_" + "a".repeat(32)
    private var now = 1_800_000_000_000L

    private fun make(
        storage: MemStorage = MemStorage(), transport: MockTransport = MockTransport(),
        debug: Boolean = false, optedOut: Boolean = false, batch: Int = 20,
    ): Triple<Engine, MemStorage, MockTransport> {
        val cfg = EngineConfig(key, "https://x.test/ingest", debug, batchSize = batch, startOptedOut = optedOut)
        val e = Engine(cfg, storage, transport, InlineScheduler(), { now },
            { DeviceInfo("android", "16", "1.2.3", "Google Pixel", "en-US") })
        return Triple(e, storage, transport)
    }

    @Test fun firstLaunchSendsExpectedEventsAndUser() {
        val (e, _, t) = make()
        e.start()
        e.screen("onboarding_1", null)
        e.track("button_tap", mapOf("id" to "cta", "n" to 3, "ok" to true))
        e.setUserProperties(mapOf("plan" to "free"))
        e.flush()

        val body = t.bodies[0]
        assertEquals(key, body.getString("appKey"))
        assertEquals("release", body.getString("environment"))
        val user = body.getJSONObject("user")
        assertEquals("android", user.getString("platform"))
        assertEquals("1.2.3", user.getString("appVersion"))
        assertEquals(36, user.getString("id").length)
        assertEquals(setOf("first_open", "session_start", "app_foreground", "screen_view", "button_tap"), t.names.toSet())
        val tap = t.bodies.flatMap { b -> (0 until b.getJSONArray("events").length()).map { b.getJSONArray("events").getJSONObject(it) } }
            .first { it.getString("name") == "button_tap" }
        assertEquals("onboarding_1", tap.getString("screen"))
        assertEquals(3, tap.getJSONObject("props").getInt("n"))
        assertTrue(tap.getJSONObject("props").getBoolean("ok"))
        assertTrue(tap.getString("ts").matches(Regex("""\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d\.\d{3}Z""")))
    }

    @Test fun userPropsAreSentOnNextFlush() {
        val (e, _, t) = make()
        e.start()
        e.setUserProperties(mapOf("plan" to "free")); e.track("after", null); e.flush()
        assertEquals("free", t.bodies.last().getJSONObject("user").getJSONObject("props").getString("plan"))
    }

    @Test fun userIdPersistsAndFirstOpenOnlyOnce() {
        val storage = MemStorage()
        val (e1, _, t1) = make(storage); e1.start(); e1.flush()
        assertTrue("first_open" in t1.names)
        val (e2, _, t2) = make(storage); e2.start(); e2.flush()
        assertEquals(e1.userId, e2.userId)
        assertFalse("first_open" in t2.names)
    }

    @Test fun serverErrorKeepsEventsAndBacksOff() {
        val t = MockTransport().apply { statuses.add(503) }
        val (e, _, _) = make(transport = t)
        e.start(); e.flush()
        assertEquals(1, t.bodies.size)
        e.flush(); assertEquals(1, t.bodies.size)           // inside 30 s backoff
        now += 31_000
        e.flush(); assertEquals(2, t.bodies.size)
        assertEquals(2, t.names.count { it == "first_open" }) // re-sent, none lost
    }

    @Test fun clientErrorDropsBatch() {
        val t = MockTransport().apply { statuses.add(401) }
        val (e, _, _) = make(transport = t)
        e.start(); e.flush(); e.flush()
        assertEquals(1, t.bodies.size)
    }

    @Test fun debugFlagTagsEnvironment() {
        val (e, _, t) = make(debug = true)
        e.start(); e.flush()
        assertEquals("debug", t.bodies[0].getString("environment"))
    }

    @Test fun optOutStopsCollecting() {
        val (e, _, t) = make(optedOut = true)
        e.start(); e.track("x", null); e.flush()
        assertEquals(0, t.bodies.size)
        e.optIn(); e.track("y", null); e.flush()
        assertEquals(listOf("y"), t.names)
    }

    @Test fun newSessionAfterTimeout() {
        val (e, _, t) = make()
        e.start(); e.flush()
        assertEquals(1, t.names.count { it == "session_start" })
        now += 10 * 60_000; e.appDidBecomeActive(); e.flush()
        assertEquals(1, t.names.count { it == "session_start" })   // short gap: same session
        now += 31 * 60_000; e.appDidBecomeActive(); e.flush()
        assertEquals(2, t.names.count { it == "session_start" })   // long gap: new session
    }

    @Test fun batchSizeTriggersImmediateFlush() {
        val (e, _, t) = make(batch = 5)
        e.start(); repeat(10) { e.track("e$it", null) }
        assertTrue(t.bodies.isNotEmpty())
    }

    @Test fun resetCreatesNewUser() {
        val (e, _, _) = make()
        e.start(); val old = e.userId
        e.reset()
        assertNotEquals(old, e.userId)
    }

    @Test fun queuePersistsAcrossLaunches() {
        val storage = MemStorage()
        val t = MockTransport().apply { statuses.add(503) }
        val (e1, _, _) = make(storage, t)
        e1.start(); e1.track("kept", null); e1.appDidEnterBackground()   // persists + failed flush
        val t2 = MockTransport()
        val (e2, _, _) = make(storage, t2)
        e2.start(); e2.flush()
        assertTrue("kept" in t2.names)
    }

    @Test fun identifyAndPurchasePayload() {
        val storage = MemStorage()
        val (e, _, t) = make(storage)
        e.start()
        e.identify("acct_42", mapOf("plan" to "pro"))
        e.track("purchase", PurchaseInfo("pro_year", 29.99, "EUR", "t2", "year", mapOf("source" to "paywall")).toProperties())
        e.flush()
        val user = t.bodies.last().getJSONObject("user")
        assertEquals("acct_42", user.getString("externalId"))
        assertEquals("pro", user.getJSONObject("props").getString("plan"))
        val ev = t.bodies.flatMap { b -> (0 until b.getJSONArray("events").length()).map { b.getJSONArray("events").getJSONObject(it) } }
            .first { it.getString("name") == "purchase" }.getJSONObject("props")
        assertEquals("pro_year", ev.getString("productId")); assertEquals(29.99, ev.getDouble("amount"), 0.0)
        assertEquals("EUR", ev.getString("currency")); assertEquals("t2", ev.getString("transactionId")); assertEquals("year", ev.getString("period"))
        assertEquals("paywall", ev.getString("source"))

        val (e2, _, t2) = make(storage)                 // persisted across launches
        e2.start(); e2.track("x", null); e2.flush()
        assertEquals("acct_42", t2.bodies.last().getJSONObject("user").getString("externalId"))
        e2.reset(); e2.track("y", null); e2.flush()
        assertFalse(t2.bodies.last().getJSONObject("user").has("externalId"))
    }
}
