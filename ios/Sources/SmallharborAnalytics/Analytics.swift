import Foundation

/// Smallharbor Analytics for native iOS / macOS / tvOS apps.
///
///     Analytics.configure(appKey: "shk_...", endpoint: "https://<project>.supabase.co/functions/v1/ingest")
///     Analytics.screen("onboarding_1")
///     Analytics.track("event_created", ["sport": "football", "players": 10])
public enum Analytics {
    private static let lock = NSLock()
    private static var engine: Engine?
    private static var pending: [(Engine) -> Void] = []
    private static var started = false

    /// Call once, as early as possible (e.g. in `App.init` or `application(_:didFinishLaunchingWithOptions:)`).
    ///
    /// - Parameter debug: `true` tags this build's users and events as "debug" (separate Debug view in the
    ///   dashboard). Defaults to the `DEBUG` compile flag.
    public static func configure(
        appKey: String,
        endpoint: String,
        debug: Bool? = nil,
        verbose: Bool = false,
        appVersion: String? = nil,
        flushInterval: TimeInterval = 15,
        batchSize: Int = 20,
        startOptedOut: Bool = false
    ) {
        guard let url = URL(string: endpoint) else {
            print("[smallharbor] invalid endpoint"); return
        }
        #if DEBUG
        let defaultDebug = true
        #else
        let defaultDebug = false
        #endif
        let config = Engine.Config(appKey: appKey, endpoint: url, debug: debug ?? defaultDebug, verbose: verbose,
                                   flushInterval: flushInterval, batchSize: min(batchSize, Engine.maxBatch),
                                   appVersion: appVersion, startOptedOut: startOptedOut)
        configure(engine: Engine(config: config, storage: UserDefaultsStorage(), transport: URLSessionTransport(),
                                 device: currentDeviceInfo))
    }

    static func configure(engine e: Engine) {
        lock.lock()
        guard !started else { lock.unlock(); return }
        started = true
        engine = e
        let replay = pending
        pending = []
        lock.unlock()
        e.start(pending: replay.map { op in { op(e) } })
        bindLifecycle(e)
    }

    /// Track a custom event: `Analytics.track("purchase_completed", ["plan": "annual"])`.
    public static func track(_ name: String, _ properties: AnalyticsProperties? = nil) {
        run { $0.track(name, properties) }
    }

    /// Track a screen view: `Analytics.screen("paywall")`.
    public static func screen(_ name: String, _ properties: AnalyticsProperties? = nil) {
        run { $0.screen(name, properties) }
    }

    /// Link this device's anonymous user to your own account id (e.g. after sign-in). Persisted until `reset()`.
    public static func identify(_ accountId: String, _ properties: AnalyticsProperties? = nil) {
        run { $0.identify(accountId, properties) }
    }

    /// First or one-time purchase (also consumables and lifetime unlocks).
    public static func purchase(_ info: PurchaseInfo) { run { $0.track(PurchaseKind.purchase.rawValue, info.properties) } }
    /// Subscription renewal.
    public static func renewal(_ info: PurchaseInfo) { run { $0.track(PurchaseKind.renewal.rawValue, info.properties) } }
    /// Free trial started. A later purchase or renewal by the same user counts as a trial conversion.
    public static func trialStarted(_ info: PurchaseInfo) { run { $0.track(PurchaseKind.trialStarted.rawValue, info.properties) } }
    /// Refund (subtracts from revenue).
    public static func refund(_ info: PurchaseInfo) { run { $0.track(PurchaseKind.refund.rawValue, info.properties) } }
    /// Subscription cancelled (auto-renew turned off). Counts as zero revenue.
    public static func cancelSubscription(_ info: PurchaseInfo) { run { $0.track(PurchaseKind.cancel.rawValue, info.properties) } }
    /// Marks a subscription expired right away (the app saw StoreKit report it as ended). Safe to repeat.
    public static func subscriptionExpired(_ info: PurchaseInfo) { run { $0.track("subscription_expired", info.properties) } }
    /// Brings the subscription row up to date without counting revenue: for an existing subscription seen when
    /// the SDK is first added (or re-synced). `startedAt` is when the subscription originally began.
    public static func subscriptionSync(_ info: PurchaseInfo, startedAt: Date? = nil) {
        var p = info.properties
        if let startedAt { p["startedAt"] = .string(ISO8601DateFormatter().string(from: startedAt)) }
        run { $0.track("subscription_sync", p) }
    }

    /// Attach properties to the user profile (merged and persisted).
    public static func setUserProperties(_ properties: AnalyticsProperties) {
        run { $0.setUserProperties(properties) }
    }

    /// Send queued events now.
    public static func flush() { run { $0.flush() } }

    /// Stop collecting and delete queued events (consent screens, settings toggle).
    public static func optOut() { run { $0.optOut() } }
    public static func optIn() { run { $0.optIn() } }

    /// Forget this user and start fresh with a new anonymous ID.
    public static func reset() { run { $0.reset() } }

    /// The anonymous user ID (nil before `configure`).
    public static var userId: String? {
        lock.lock(); let e = engine; lock.unlock()
        guard let e else { return nil }
        let id = e.queue.sync { e.userId }
        return id.isEmpty ? nil : id
    }

    /// What the Store module needs to talk to the backend; nil before `configure`.
    static func storeContext() -> StoreContext? {
        lock.lock(); let e = engine; lock.unlock()
        guard let e else { return nil }
        return e.queue.sync {
            guard !e.userId.isEmpty else { return nil }
            return StoreContext(appKey: e.appKey, baseURL: e.endpoint.deletingLastPathComponent().appendingPathComponent("sdk"),
                                debug: e.isDebug, userId: e.userId, account: e.account)
        }
    }

    private static func run(_ op: @escaping (Engine) -> Void) {
        lock.lock()
        if let e = engine { lock.unlock(); op(e); return }
        if pending.count < 100 { pending.append(op) } // before configure(): replayed afterwards
        lock.unlock()
    }
}
