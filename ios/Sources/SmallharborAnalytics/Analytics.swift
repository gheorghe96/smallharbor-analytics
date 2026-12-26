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

    private static func run(_ op: @escaping (Engine) -> Void) {
        lock.lock()
        if let e = engine { lock.unlock(); op(e); return }
        if pending.count < 100 { pending.append(op) } // before configure(): replayed afterwards
        lock.unlock()
    }
}
