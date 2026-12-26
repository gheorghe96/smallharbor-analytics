import XCTest
@testable import SmallharborAnalytics

final class MemoryStorage: AnalyticsStorage, @unchecked Sendable {
    private var m: [String: String] = [:]
    private let lock = NSLock()
    func string(forKey key: String) -> String? { lock.lock(); defer { lock.unlock() }; return m[key] }
    func set(_ value: String?, forKey key: String) { lock.lock(); m[key] = value; lock.unlock() }
}

final class MockTransport: AnalyticsTransport, @unchecked Sendable {
    private let lock = NSLock()
    private(set) var bodies: [[String: Any]] = []
    var statuses: [Int] = []          // consumed first-in-first-out, then 200
    func post(url: URL, body: Data, completion: @escaping @Sendable (Int) -> Void) {
        lock.lock()
        bodies.append((try? JSONSerialization.jsonObject(with: body)) as? [String: Any] ?? [:])
        let s = statuses.isEmpty ? 200 : statuses.removeFirst()
        lock.unlock()
        completion(s)
    }
    var names: [String] {
        lock.lock(); defer { lock.unlock() }
        return bodies.flatMap { ($0["events"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String } }
    }
    var count: Int { lock.lock(); defer { lock.unlock() }; return bodies.count }
}

final class Clock: @unchecked Sendable { var t = Date(timeIntervalSince1970: 1_800_000_000) }

final class AnalyticsTests: XCTestCase {
    let key = "shk_" + String(repeating: "a", count: 32)

    func make(storage: MemoryStorage = MemoryStorage(), transport: MockTransport = MockTransport(),
              clock: Clock = Clock(), debug: Bool = false, optedOut: Bool = false, batch: Int = 20) -> (Engine, MemoryStorage, MockTransport, Clock) {
        var cfg = Engine.Config(appKey: key, endpoint: URL(string: "https://x.test/ingest")!, debug: debug, verbose: false)
        cfg.startOptedOut = optedOut; cfg.batchSize = batch; cfg.flushInterval = 3600
        let e = Engine(config: cfg, storage: storage, transport: transport, now: { clock.t },
                       device: { DeviceInfo(platform: "ios", osVersion: "27.2", appVersion: "1.2.3", deviceModel: "iPhone", locale: "en-US") })
        return (e, storage, transport, clock)
    }
    func settle(_ e: Engine) { e.queue.sync {} }

    func testFirstLaunchSendsExpectedEventsAndUser() {
        let (e, _, t, _) = make()
        e.start(); e.screen("onboarding_1", nil); e.track("button_tap", ["id": "cta", "n": 3, "ok": true])
        e.setUserProperties(["plan": "free"]); settle(e); e.flush(); settle(e)

        XCTAssertGreaterThanOrEqual(t.count, 1)   // start() flushes on its own, later events follow
        let body = t.bodies[0]
        XCTAssertEqual(body["appKey"] as? String, key)
        XCTAssertEqual(body["environment"] as? String, "release")
        let user = body["user"] as! [String: Any]
        XCTAssertEqual(user["platform"] as? String, "ios")
        XCTAssertEqual(user["appVersion"] as? String, "1.2.3")
        XCTAssertNotNil(UUID(uuidString: user["id"] as! String))
        XCTAssertEqual(Set(t.names), ["first_open", "session_start", "app_foreground", "screen_view", "button_tap"])
        let events = t.bodies.flatMap { $0["events"] as! [[String: Any]] }
        let tap = events.first { $0["name"] as? String == "button_tap" }!
        XCTAssertEqual(tap["screen"] as? String, "onboarding_1")
        XCTAssertEqual((tap["props"] as! [String: Any])["n"] as? Int, 3)
    }

    func testUserPropsAreSentOnNextFlush() {
        let (e, _, t, _) = make()
        e.start(); settle(e); e.flush(); settle(e)          // initial flush done
        e.setUserProperties(["plan": "free"]); e.track("after_props", nil); settle(e); e.flush(); settle(e)
        let user = t.bodies.last!["user"] as! [String: Any]
        XCTAssertEqual((user["props"] as! [String: Any])["plan"] as? String, "free")
    }

    func testUserIdPersistsAndFirstOpenOnlyOnce() {
        let storage = MemoryStorage()
        let (e1, _, t1, _) = make(storage: storage)
        e1.start(); settle(e1); e1.flush(); settle(e1)
        let id1 = e1.userId
        XCTAssertTrue(t1.names.contains("first_open"))
        e1.shutdown()

        let (e2, _, t2, _) = make(storage: storage)
        e2.start(); settle(e2); e2.flush(); settle(e2)
        XCTAssertEqual(e2.userId, id1)
        XCTAssertFalse(t2.names.contains("first_open"))
    }

    func testServerErrorKeepsEventsAndBacksOff() {
        let t = MockTransport(); t.statuses = [503]
        let (e, _, _, clock) = make(transport: t)
        e.start(); settle(e); e.flush(); settle(e)
        XCTAssertEqual(t.count, 1)                       // first attempt failed
        e.flush(); settle(e)
        XCTAssertEqual(t.count, 1)                       // inside the 30 s backoff: not retried
        clock.t = clock.t.addingTimeInterval(31)
        e.flush(); settle(e)
        XCTAssertEqual(t.count, 2)
        XCTAssertTrue(t.names.filter { $0 == "first_open" }.count == 2) // same events re-sent, none lost
    }

    func testClientErrorDropsBatch() {
        let t = MockTransport(); t.statuses = [401]
        let (e, _, _, _) = make(transport: t)
        e.start(); settle(e); e.flush(); settle(e)
        e.flush(); settle(e)
        XCTAssertEqual(t.count, 1)                       // rejected batch was dropped, nothing left to send
    }

    func testDebugFlagTagsEnvironment() {
        let (e, _, t, _) = make(debug: true)
        e.start(); settle(e); e.flush(); settle(e)
        XCTAssertEqual(t.bodies[0]["environment"] as? String, "debug")
    }

    func testOptOutStopsCollecting() {
        let (e, _, t, _) = make(optedOut: true)
        e.start(); e.track("x", nil); settle(e); e.flush(); settle(e)
        XCTAssertEqual(t.count, 0)
        e.optIn(); e.track("y", nil); settle(e); e.flush(); settle(e)
        XCTAssertEqual(t.names, ["y"])
    }

    func testNewSessionAfterTimeout() {
        let (e, _, t, clock) = make()
        func sessions() -> Int { t.names.filter { $0 == "session_start" }.count }
        e.start(); settle(e); e.flush(); settle(e)
        XCTAssertEqual(sessions(), 1)                                      // launch session
        clock.t = clock.t.addingTimeInterval(10 * 60); e.appDidBecomeActive(); settle(e)
        e.flush(); settle(e)
        XCTAssertEqual(sessions(), 1)                                      // short gap: same session
        clock.t = clock.t.addingTimeInterval(31 * 60); e.appDidBecomeActive(); settle(e)
        e.flush(); settle(e)
        XCTAssertEqual(sessions(), 2)                                      // long gap: new session
    }

    func testBatchSizeTriggersImmediateFlush() {
        let (e, _, t, _) = make(batch: 5)
        e.start(); for i in 0..<10 { e.track("e\(i)", nil) }
        settle(e); settle(e)
        XCTAssertGreaterThanOrEqual(t.count, 1)
    }

    func testResetCreatesNewUser() {
        let (e, _, _, _) = make()
        e.start(); settle(e); let old = e.userId
        e.reset(); settle(e)
        XCTAssertNotEqual(e.userId, old)
    }
}

final class RevenueTests: XCTestCase {
    func testPurchasePropertiesMatchServerContract() {
        let info = PurchaseInfo(productId: "pro_year", amount: 29.99, currency: "EUR", transactionId: "t2", period: "year",
                                extra: ["source": "paywall"])
        let p = jsonObject(info.properties)
        XCTAssertEqual(p["productId"] as? String, "pro_year")
        XCTAssertEqual(p["amount"] as? Double, 29.99)
        XCTAssertEqual(p["currency"] as? String, "EUR")
        XCTAssertEqual(p["transactionId"] as? String, "t2")
        XCTAssertEqual(p["period"] as? String, "year")
        XCTAssertEqual(p["source"] as? String, "paywall")
        XCTAssertEqual(PurchaseKind.trialStarted.rawValue, "trial_started")
    }

    func testIdentifyIsSentAndPersistedAndResetClears() {
        let key = "shk_" + String(repeating: "a", count: 32)
        let storage = MemoryStorage(), t = MockTransport()
        var cfg = Engine.Config(appKey: key, endpoint: URL(string: "https://x.test/i")!, debug: false, verbose: false)
        cfg.flushInterval = 3600
        let mk = { Engine(config: cfg, storage: storage, transport: t, device: { DeviceInfo() }) }
        let e = mk()
        e.start(); e.identify("acct_42", ["plan": "pro"]); e.track(PurchaseKind.purchase.rawValue, PurchaseInfo(productId: "p", amount: 1).properties)
        e.queue.sync {}; e.flush(); e.queue.sync {}
        let user = t.bodies.last!["user"] as! [String: Any]
        XCTAssertEqual(user["externalId"] as? String, "acct_42")
        XCTAssertEqual((user["props"] as! [String: Any])["plan"] as? String, "pro")
        e.shutdown()

        let e2 = mk(); e2.start(); e2.queue.sync {}; e2.track("x", nil); e2.queue.sync {}; e2.flush(); e2.queue.sync {}
        XCTAssertEqual((t.bodies.last!["user"] as! [String: Any])["externalId"] as? String, "acct_42")
        e2.reset(); e2.track("y", nil); e2.queue.sync {}; e2.flush(); e2.queue.sync {}
        XCTAssertNil((t.bodies.last!["user"] as! [String: Any])["externalId"])
    }
}
