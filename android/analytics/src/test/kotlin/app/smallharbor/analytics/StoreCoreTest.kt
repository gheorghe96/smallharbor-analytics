package app.smallharbor.analytics

import kotlinx.coroutines.runBlocking
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test
import java.time.Instant

private class MemStore : AnalyticsStorage {
    val m = HashMap<String, String>()
    override fun get(key: String) = m[key]
    override fun set(key: String, value: String?) { if (value == null) m.remove(key) else m[key] = value }
}

private class FakeApi : StoreApi {
    val responses = HashMap<String, StoreResponse>()
    val calls = ArrayList<Triple<String, JSONObject, StoreContext>>()
    override suspend fun post(route: String, body: JSONObject, ctx: StoreContext): StoreResponse {
        calls.add(Triple(route, body, ctx))
        return responses[route] ?: StoreResponse(0, "")
    }
}

class StoreCoreTest {
    private var now = 1_800_000_000_000L
    private var ctx: StoreContext? = StoreContext("shk_x", "https://x/functions/v1/sdk", true, "8910eb1a-1111-4222-8333-444455556666", null)
    private val storage = MemStore()
    private val api = FakeApi()
    private fun core() = StoreCore(api, storage, { ctx }, { now })
    private fun iso(ms: Long) = Instant.ofEpochMilli(ms).toString()

    private fun body(expires: Long?, cacheUntil: Long, active: Boolean = true) = StoreResponse(200, """
        {"entitlements":{"pro":{"active":$active,"productId":"pro:monthly","expiresAt":${expires?.let { "\"${iso(it)}\"" } ?: "null"},"willRenew":true,"isTrial":false}},
         "serverTime":"${iso(now)}","cacheUntil":"${iso(cacheUntil)}"}""")

    @Test fun notConfigured() = runBlocking {
        ctx = null
        try { core().refresh(); fail() } catch (e: StoreException) { assertEquals(StoreException.Code.NOT_CONFIGURED, e.code) }
        assertFalse(core().isEntitled("pro"))
    }

    @Test fun refreshCachesAndAnswersOffline() = runBlocking {
        api.responses["entitlements"] = body(now + 30 * DAY, now + 7 * DAY)
        val c = core()
        assertFalse(c.isEntitled("pro"))
        assertTrue(c.refresh().isActive("pro", now))
        assertTrue(c.isEntitled("pro"))
        api.responses.clear()
        assertTrue(core().isEntitled("pro"))      // next launch: read from storage, no network
    }

    @Test fun cacheStopsBeingTrustedAfterDeadline() = runBlocking {
        api.responses["entitlements"] = body(now + 30 * DAY, now + 3600_000)
        val c = core(); c.refresh()
        assertTrue(c.isEntitled("pro"))
        now += 7200_000
        assertFalse(c.isEntitled("pro"))
    }

    @Test fun entitlementEndsAtItsOwnExpiry() = runBlocking {
        api.responses["entitlements"] = body(now + 600_000, now + DAY)
        val c = core(); c.refresh()
        assertTrue(c.isEntitled("pro"))
        now += 601_000
        assertFalse(c.isEntitled("pro"))
    }

    @Test fun cacheBelongsToOneUser() = runBlocking {
        api.responses["entitlements"] = body(null, now + DAY)
        val c = core(); c.refresh()
        assertTrue(c.isEntitled("pro"))
        ctx = ctx!!.copy(userId = "aaaaaaaa-1111-4222-8333-444455556666")   // after reset()
        assertFalse(c.isEntitled("pro"))
    }

    @Test fun lifetimeAndMicrosecondDates() = runBlocking {
        api.responses["entitlements"] = StoreResponse(200, """
            {"entitlements":{"pro":{"active":true,"productId":"life","expiresAt":null,"willRenew":false,"isTrial":false}},
             "cacheUntil":"2031-01-04T12:00:00.123456+00:00"}""")
        val c = core(); c.refresh()
        assertTrue(c.isEntitled("pro"))
        assertNull(c.current().all["pro"]?.expiresAtMillis)
    }

    @Test fun serverErrorsMapToStoreErrors() = runBlocking {
        val c = core()
        api.responses["entitlements"] = StoreResponse(503, "{}")
        try { c.refresh(); fail() } catch (e: StoreException) { assertEquals(StoreException.Code.NETWORK, e.code) }
        api.responses["validate"] = StoreResponse(400, """{"error":"invalid_purchase"}""")
        try { c.validateGoogle("tok", "pro", false); fail() } catch (e: StoreException) {
            assertEquals(StoreException.Code.REJECTED, e.code); assertEquals("invalid_purchase", e.message)
        }
        api.responses["validate"] = StoreResponse(0, "")
        try { c.validateGoogle("tok", "pro", false); fail() } catch (e: StoreException) { assertEquals(StoreException.Code.NETWORK, e.code) }
    }

    @Test fun validateSendsTokenAndProductTypeAndUpdatesCache() = runBlocking {
        api.responses["validate"] = body(now + DAY, now + 3600_000)
        val c = core()
        assertTrue(c.validateGoogle("the-token", "lifetime", oneTime = true).isActive("pro", now))
        val (route, b, _) = api.calls.first()
        assertEquals("validate", route)
        assertEquals("the-token", b.getString("purchaseToken"))
        assertEquals("lifetime", b.getString("productId"))
        assertEquals("inapp", b.getString("productType"))
        assertTrue(c.isEntitled("pro"))
        api.calls.clear()
        c.validateGoogle("t2", "pro", oneTime = false)
        assertFalse(api.calls.first().second.has("productType"))
    }

    @Test fun loginUsesTheAccountAndCachesForIt() = runBlocking {
        api.responses["login"] = body(null, now + DAY)
        val c = core()
        c.login("acct-1")
        assertEquals("acct-1", api.calls.first().third.account)
        ctx = ctx!!.copy(account = "acct-1")
        assertTrue(c.isEntitled("pro"))
        ctx = ctx!!.copy(account = null)          // logged out: different identity, cache not trusted
        assertFalse(c.isEntitled("pro"))
    }

    @Test fun offlineGrantUnlocksOnlyWhatTheProductGrantsForAtMostADay() {
        val c = core()
        c.learn(mapOf("pro:yearly" to listOf("pro"), "ad_free" to listOf("no_ads")))
        val e = c.grantLocally("pro:yearly", now + 365 * DAY)
        assertTrue(e.isActive("pro", now)); assertFalse(e.isActive("no_ads", now))
        assertTrue(c.isEntitled("pro"))
        now += 25 * 3600_000
        assertFalse(c.isEntitled("pro"))
    }

    @Test fun unknownProductGrantsNothingOffline() = assertTrue(core().grantLocally("mystery", null).all.isEmpty())

    @Test fun clearForgetsEverythingAndNotifies() = runBlocking {
        api.responses["entitlements"] = body(null, now + DAY)
        val c = core(); c.refresh()
        assertTrue(c.updates.value.isActive("pro", now))
        c.clear()
        assertTrue(c.updates.value.all.isEmpty())
        assertFalse(c.isEntitled("pro"))
        assertNull(storage.get(StoreCore.K_SNAPSHOT))
    }

    @Test fun offeringsWireFormatDecodes() {
        val w = StoreJson.parseOfferings(JSONObject("""
            {"current":{"key":"default","packages":[{"id":"p1","kind":"annual","appleProductId":null,"googleProductId":"pro:yearly","entitlements":["pro"]}]},"offerings":[]}"""))
        assertEquals("pro:yearly", w.current!!.packages[0].googleProductId)
        assertNull(w.current!!.packages[0].appleProductId)
        assertEquals(listOf("pro"), w.current!!.packages[0].entitlements)
        assertEquals(1, w.all.size)    // current is included
        assertEquals(PackageKind.ANNUAL, PackageKind.of("annual"))
        assertEquals(PackageKind.CUSTOM, PackageKind.of("weird"))
    }

    private companion object { const val DAY = 86_400_000L }
}
