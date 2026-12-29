import XCTest
@testable import SmallharborAnalytics

final class FakeAPI: StoreAPI, @unchecked Sendable {
    var responses: [String: (Int, String)] = [:]
    var calls: [(route: String, body: [String: Any], ctx: StoreContext)] = []
    func post(_ route: String, body: [String: Any], ctx: StoreContext) async -> (status: Int, data: Data) {
        calls.append((route, body, ctx))
        let r = responses[route] ?? (0, "")
        return (r.0, Data(r.1.utf8))
    }
}

final class StoreTests: XCTestCase {
    var now = Date(timeIntervalSince1970: 1_800_000_000)
    var ctx: StoreContext? = StoreContext(appKey: "shk_x", baseURL: URL(string: "https://x/functions/v1/sdk")!, debug: true,
                                          userId: "8910eb1a-1111-4222-8333-444455556666", account: nil)
    let storage = MemoryStorage()
    let api = FakeAPI()

    func core() -> StoreCore { StoreCore(api: api, storage: storage, context: { self.ctx }, now: { self.now }) }

    func iso(_ d: Date) -> String {
        let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]; return f.string(from: d)
    }
    func body(expires: Date?, cacheUntil: Date, active: Bool = true) -> String {
        let exp = expires.map { "\"\(iso($0))\"" } ?? "null"
        return """
        {"entitlements":{"pro":{"active":\(active),"productId":"pro_yearly","expiresAt":\(exp),"willRenew":true,"isTrial":false}},
         "serverTime":"\(iso(now))","cacheUntil":"\(iso(cacheUntil))"}
        """
    }

    func testNotConfigured() async {
        ctx = nil
        do { _ = try await core().refresh(); XCTFail() } catch { XCTAssertEqual(error as? Store.StoreError, .notConfigured) }
        XCTAssertFalse(core().isEntitled("pro"))
    }

    func testRefreshCachesAndAnswersOffline() async throws {
        let c = core()
        api.responses["entitlements"] = (200, body(expires: now.addingTimeInterval(86400 * 30), cacheUntil: now.addingTimeInterval(86400 * 7)))
        XCTAssertFalse(c.isEntitled("pro"))
        let e = try await c.refresh()
        XCTAssertTrue(e.isActive("pro", at: now))
        XCTAssertTrue(c.isEntitled("pro"))
        // a new instance (next launch) reads the cache, no network needed
        api.responses = [:]
        XCTAssertTrue(core().isEntitled("pro"))
    }

    func testCacheStopsBeingTrustedAfterDeadline() async throws {
        let c = core()
        api.responses["entitlements"] = (200, body(expires: now.addingTimeInterval(86400 * 30), cacheUntil: now.addingTimeInterval(3600)))
        try await c.refresh()
        XCTAssertTrue(c.isEntitled("pro"))
        now = now.addingTimeInterval(7200)
        XCTAssertFalse(c.isEntitled("pro"))
    }

    func testEntitlementEndsAtItsOwnExpiry() async throws {
        let c = core()
        api.responses["entitlements"] = (200, body(expires: now.addingTimeInterval(600), cacheUntil: now.addingTimeInterval(86400)))
        try await c.refresh()
        XCTAssertTrue(c.isEntitled("pro"))
        now = now.addingTimeInterval(601)
        XCTAssertFalse(c.isEntitled("pro"))
    }

    func testCacheBelongsToOneUser() async throws {
        let c = core()
        api.responses["entitlements"] = (200, body(expires: nil, cacheUntil: now.addingTimeInterval(86400)))
        try await c.refresh()
        XCTAssertTrue(c.isEntitled("pro"))
        ctx?.userId = "aaaaaaaa-1111-4222-8333-444455556666"   // after reset(): a different anonymous user
        XCTAssertFalse(c.isEntitled("pro"))
    }

    func testLifetimeAndMicrosecondDates() async throws {
        let c = core()
        api.responses["entitlements"] = (200, """
        {"entitlements":{"pro":{"active":true,"productId":"life","expiresAt":null,"willRenew":false,"isTrial":false}},
         "cacheUntil":"2030-01-04T12:00:00.123456+00:00"}
        """)
        try await c.refresh()
        XCTAssertTrue(c.isEntitled("pro"))
        XCTAssertNil(c.current().all["pro"]?.expiresAt)
    }

    func testServerErrorsMapToStoreErrors() async {
        let c = core()
        api.responses["entitlements"] = (503, "{}")
        do { _ = try await c.refresh(); XCTFail() } catch { XCTAssertEqual(error as? Store.StoreError, .network) }
        api.responses["validate"] = (403, "{\"error\":\"wrong_bundle\"}")
        do { _ = try await c.validate(signedTransaction: "jws"); XCTFail() } catch { XCTAssertEqual(error as? Store.StoreError, .rejected("wrong_bundle")) }
        api.responses["validate"] = (0, "")
        do { _ = try await c.validate(signedTransaction: "jws"); XCTFail() } catch { XCTAssertEqual(error as? Store.StoreError, .network) }
    }

    func testValidateSendsTheSignedTransactionAndUpdatesCache() async throws {
        let c = core()
        api.responses["validate"] = (200, body(expires: now.addingTimeInterval(86400), cacheUntil: now.addingTimeInterval(3600)))
        let e = try await c.validate(signedTransaction: "the.jws.token")
        XCTAssertTrue(e.isActive("pro", at: now))
        XCTAssertEqual(api.calls.first?.route, "validate")
        XCTAssertEqual(api.calls.first?.body["signedTransaction"] as? String, "the.jws.token")
        XCTAssertTrue(c.isEntitled("pro"))
    }

    func testLoginUsesTheAccountAndCachesForIt() async throws {
        let c = core()
        api.responses["login"] = (200, body(expires: nil, cacheUntil: now.addingTimeInterval(86400)))
        try await c.login(account: "acct-1")
        XCTAssertEqual(api.calls.first?.ctx.account, "acct-1")
        ctx?.account = "acct-1"                                // Analytics.identify has now stored it
        XCTAssertTrue(c.isEntitled("pro"))
        ctx?.account = nil                                     // logged out: different identity, cache not trusted
        XCTAssertFalse(c.isEntitled("pro"))
    }

    func testOfflineGrantUnlocksOnlyWhatTheProductGrantsForAtMostADay() {
        let c = core()
        c.learn(productEntitlements: ["pro_yearly": ["pro"], "ad_free": ["no_ads"]])
        let e = c.grantLocally(productId: "pro_yearly", expiresAt: now.addingTimeInterval(86400 * 365))
        XCTAssertTrue(e.isActive("pro", at: now))
        XCTAssertFalse(e.isActive("no_ads", at: now))
        XCTAssertTrue(c.isEntitled("pro"))
        now = now.addingTimeInterval(25 * 3600)
        XCTAssertFalse(c.isEntitled("pro"))                    // an unverified-by-server grant does not last
    }

    func testLocalXcodeGrantSurvivesServerRefreshButServerWins() async throws {
        let c = core()
        c.learn(productEntitlements: ["pro_yearly": ["pro"], "extra": ["plus"]])
        c.grantLocalTest(productId: "pro_yearly", expiresAt: nil)
        XCTAssertTrue(c.isEntitled("pro"))
        // the server knows nothing about the local test purchase: a refresh must not wipe it
        api.responses["entitlements"] = (200, #"{"entitlements":{},"cacheUntil":"\#(iso(now.addingTimeInterval(86400)))"}"#)
        try await c.refresh()
        XCTAssertTrue(c.isEntitled("pro"))
        // a real server answer for the same key wins
        api.responses["entitlements"] = (200, body(expires: now.addingTimeInterval(60), cacheUntil: now.addingTimeInterval(86400)))
        let e = try await c.refresh()
        XCTAssertEqual(e.all["pro"]?.productId, "pro_yearly")
        c.clear()
        XCTAssertFalse(c.isEntitled("pro"))
    }

    func testUnknownProductGrantsNothingOffline() {
        let c = core()
        XCTAssertTrue(c.grantLocally(productId: "mystery", expiresAt: nil).all.isEmpty)
    }

    func testClearForgetsEverythingAndNotifiesStreams() async throws {
        let c = core()
        api.responses["entitlements"] = (200, body(expires: nil, cacheUntil: now.addingTimeInterval(86400)))
        try await c.refresh()
        var it = c.updates().makeAsyncIterator()
        let first = await it.next()
        XCTAssertTrue(first?.isActive("pro", at: now) == true)   // current value is replayed on subscribe
        c.clear()
        let after = await it.next()
        XCTAssertEqual(after?.all.isEmpty, true)
        XCTAssertFalse(c.isEntitled("pro"))
        XCTAssertNil(storage.string(forKey: StoreCore.kSnapshot))
    }

    func testOfferingsWireFormatDecodes() throws {
        let json = """
        {"current":{"key":"default","packages":[{"id":"p1","kind":"annual","appleProductId":"pro_yearly","googleProductId":null,"entitlements":["pro"]}]},
         "offerings":[]}
        """
        let r = try StoreJSON.decoder.decode(OfferingsResponse.self, from: Data(json.utf8))
        XCTAssertEqual(r.current?.packages.first?.appleProductId, "pro_yearly")
        XCTAssertEqual(r.current?.packages.first?.entitlements, ["pro"])
    }

    // MARK: credits (wallet)

    func walletJSON(total: Int = 100) -> String {
        "{\"subscription\":80,\"extra\":\(total - 80),\"bonus\":0,\"total\":\(total),\"nextExpiry\":\"2027-01-05T10:00:00.123456Z\"}"
    }

    func testCreditsOffMeansNilAndNothingAffordable() async throws {
        let c = core()
        api.responses["credits"] = (200, "{\"enabled\":false}")
        let r = try await c.fetchCredits()
        XCTAssertNil(r)
        XCTAssertNil(c.cachedCredits())
        XCTAssertFalse(c.canAfford(1))
    }

    func testCreditsFetchCacheAndCanAfford() async throws {
        let c = core()
        api.responses["credits"] = (200, "{\"enabled\":true,\"credits\":\(walletJSON())}")
        let r = try await c.fetchCredits()
        XCTAssertEqual(r?.total, 100)
        XCTAssertEqual(r?.subscription, 80)
        XCTAssertNotNil(r?.nextExpiry)
        XCTAssertTrue(c.canAfford(100))
        XCTAssertFalse(c.canAfford(101))
        XCTAssertFalse(c.canAfford(-1))
        // next launch, offline: the cache answers
        api.responses = [:]
        XCTAssertEqual(core().cachedCredits()?.total, 100)
        XCTAssertTrue(core().canAfford(50))
    }

    func testWalletBelongsToOneUser() async throws {
        let c = core()
        api.responses["credits"] = (200, "{\"enabled\":true,\"credits\":\(walletJSON())}")
        _ = try await c.fetchCredits()
        ctx?.userId = "99999999-1111-4222-8333-444455556666"
        XCTAssertNil(c.cachedCredits())
        XCTAssertFalse(c.canAfford(1))
    }

    func testValidateReportsGrantedCreditsAndUpdatesWallet() async throws {
        let c = core()
        var updates: [Int?] = []
        let stream = c.creditUpdates()
        let task = Task { for await v in stream { updates.append(v?.total); if updates.count == 2 { break } } }
        api.responses["validate"] = (200, """
        {"entitlements":{},"cacheUntil":"\(iso(now.addingTimeInterval(3600)))","credits":\(walletJSON(total: 150)),"grantedCredits":50,"consumable":true}
        """)
        let v = try await c.validateDetailed(signedTransaction: "jws")
        XCTAssertEqual(v.granted, 50)
        XCTAssertTrue(v.consumable)
        XCTAssertEqual(c.cachedCredits()?.total, 150)
        _ = await task.value
        XCTAssertEqual(updates, [nil, 150])
    }

    func testValidateWithoutWalletLeavesItAlone() async throws {
        let c = core()
        api.responses["validate"] = (200, body(expires: now.addingTimeInterval(86400), cacheUntil: now.addingTimeInterval(3600)))
        let v = try await c.validateDetailed(signedTransaction: "jws")
        XCTAssertNil(v.granted)
        XCTAssertFalse(v.consumable)
        XCTAssertNil(c.cachedCredits())
    }

    func testClearForgetsTheWallet() async throws {
        let c = core()
        api.responses["credits"] = (200, "{\"enabled\":true,\"credits\":\(walletJSON())}")
        _ = try await c.fetchCredits()
        c.clear()
        XCTAssertNil(c.cachedCredits())
        XCTAssertNil(core().cachedCredits())
    }

    func testOfferingsWireCarriesCreditsAndConsumable() throws {
        let json = """
        {"current":{"key":"default","packages":[
          {"id":"p1","kind":"weekly","appleProductId":"pix_week","googleProductId":null,"entitlements":["pro"],"credits":100},
          {"id":"p2","kind":"custom","appleProductId":"pix_pack50","googleProductId":null,"entitlements":[],"credits":50,"consumable":true}]},"offerings":[]}
        """
        let r = try StoreJSON.decoder.decode(OfferingsResponse.self, from: Data(json.utf8))
        XCTAssertEqual(r.current?.packages[0].credits, 100)
        XCTAssertNil(r.current?.packages[0].consumable)
        XCTAssertEqual(r.current?.packages[1].consumable, true)
    }
}
