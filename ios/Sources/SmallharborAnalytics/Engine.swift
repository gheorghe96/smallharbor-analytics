import Foundation

public protocol AnalyticsStorage: AnyObject, Sendable {
    func string(forKey key: String) -> String?
    func set(_ value: String?, forKey key: String)
}

/// Default storage: UserDefaults.
public final class UserDefaultsStorage: AnalyticsStorage, @unchecked Sendable {
    private let defaults: UserDefaults
    public init(defaults: UserDefaults = .standard) { self.defaults = defaults }
    public func string(forKey key: String) -> String? { defaults.string(forKey: key) }
    public func set(_ value: String?, forKey key: String) {
        if let value { defaults.set(value, forKey: key) } else { defaults.removeObject(forKey: key) }
    }
}

/// Sends one batch. `completion` gets the HTTP status, or 0 for a network error.
protocol AnalyticsTransport: AnyObject, Sendable {
    func post(url: URL, body: Data, completion: @escaping @Sendable (Int) -> Void)
}

final class URLSessionTransport: AnalyticsTransport, @unchecked Sendable {
    private let session: URLSession
    init(session: URLSession = URLSession(configuration: .ephemeral)) { self.session = session }
    func post(url: URL, body: Data, completion: @escaping @Sendable (Int) -> Void) {
        var req = URLRequest(url: url, timeoutInterval: 10)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "content-type")
        req.httpBody = body
        session.dataTask(with: req) { _, resp, _ in
            completion((resp as? HTTPURLResponse)?.statusCode ?? 0)
        }.resume()
    }
}

struct DeviceInfo {
    var platform: String?
    var osVersion: String?
    var appVersion: String?
    var deviceModel: String?
    var locale: String?
}

/// All state lives on `queue`; every entry point hops onto it.
final class Engine: @unchecked Sendable {
    struct Config {
        var appKey: String
        var endpoint: URL
        var debug: Bool
        var verbose: Bool
        var flushInterval: TimeInterval = 15
        var batchSize: Int = 20
        var sessionTimeout: TimeInterval = 30 * 60
        var appVersion: String?
        var startOptedOut = false
    }

    static let kUser = "smallharbor.user"
    static let kQueue = "smallharbor.queue"
    static let kOptOut = "smallharbor.optout"
    static let kUserProps = "smallharbor.userprops"
    static let kExternal = "smallharbor.external"
    static let maxQueue = 1000
    static let maxBatch = 100

    let queue = DispatchQueue(label: "app.smallharbor.analytics")
    private let cfg: Config
    private let storage: AnalyticsStorage
    private let transport: AnalyticsTransport
    private let now: () -> Date
    private let device: () -> DeviceInfo

    private(set) var userId = ""
    private var userProps: [String: Any] = [:]
    private var externalId: String?
    private var events: [[String: Any]] = []
    private var optedOut = false
    private var sessionId: String?
    private var currentScreen: String?
    private var lastActiveAt = Date.distantPast
    private var flushing = false
    private var backoffUntil = Date.distantPast
    private var persistScheduled = false
    private var timer: DispatchSourceTimer?

    init(config: Config, storage: AnalyticsStorage, transport: AnalyticsTransport,
         now: @escaping () -> Date = Date.init, device: @escaping () -> DeviceInfo) {
        self.cfg = config; self.storage = storage; self.transport = transport
        self.now = now; self.device = device
    }

    // Read-only context for the Store module (purchases API lives next to the ingest endpoint).
    var appKey: String { cfg.appKey }
    var endpoint: URL { cfg.endpoint }
    var isDebug: Bool { cfg.debug }
    /// The developer's own account id set by `identify`/`Store.logIn`. Read on `queue`.
    var account: String? { externalId }

    private func log(_ s: @autoclosure () -> String) { if cfg.verbose { print("[smallharbor] \(s())") } }
    private func iso(_ d: Date) -> String {
        let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f.string(from: d)
    }

    // MARK: lifecycle

    func start(pending: [() -> Void] = []) {
        queue.async { [self] in
            var firstOpen = false
            if let raw = storage.string(forKey: Engine.kUser),
               let data = raw.data(using: .utf8),
               let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let id = obj["id"] as? String {
                userId = id
            } else {
                userId = UUID().uuidString.lowercased()
                firstOpen = true
                storage.set(json(["id": userId, "createdAt": iso(now())]), forKey: Engine.kUser)
            }
            userProps = decode(storage.string(forKey: Engine.kUserProps)) as? [String: Any] ?? [:]
            externalId = externalId ?? storage.string(forKey: Engine.kExternal)
            events = decode(storage.string(forKey: Engine.kQueue)) as? [[String: Any]] ?? []
            let flag = storage.string(forKey: Engine.kOptOut)
            optedOut = cfg.startOptedOut ? flag != "0" : flag == "1"
            log("ready, user \(userId)\(firstOpen ? " (new)" : "")")

            if firstOpen { enqueue(name: "first_open") }
            newSession()
            enqueue(name: "app_foreground", withSession: true)
            lastActiveAt = now()
            pending.forEach { $0() }

            let t = DispatchSource.makeTimerSource(queue: queue)
            t.schedule(deadline: .now() + cfg.flushInterval, repeating: cfg.flushInterval)
            t.setEventHandler { [weak self] in self?.flushLocked() }
            t.resume(); timer = t
            flushLocked()
        }
    }

    func appDidBecomeActive() {
        queue.async { [self] in
            guard !userId.isEmpty else { return }
            if now().timeIntervalSince(lastActiveAt) > cfg.sessionTimeout { newSession() }
            enqueue(name: "app_foreground", withSession: true)
            lastActiveAt = now()
        }
    }

    func appDidEnterBackground(completion: (() -> Void)? = nil) {
        queue.async { [self] in
            guard !userId.isEmpty else { completion?(); return }
            lastActiveAt = now()
            enqueue(name: "app_background", withSession: true)
            persistNow()
            flushLocked(completion: completion)
        }
    }

    // MARK: public operations

    func track(_ name: String, _ props: AnalyticsProperties?) {
        guard !name.isEmpty else { return }
        let ts = now()
        queue.async { [self] in enqueue(name: name, screen: currentScreen, props: jsonObject(props), withSession: true, ts: ts) }
    }

    func screen(_ name: String, _ props: AnalyticsProperties?) {
        guard !name.isEmpty else { return }
        let ts = now()
        queue.async { [self] in
            currentScreen = name
            enqueue(name: "screen_view", screen: name, props: jsonObject(props), withSession: true, ts: ts)
        }
    }

    func setUserProperties(_ props: AnalyticsProperties) {
        queue.async { [self] in
            for (k, v) in jsonObject(props) { userProps[k] = v }
            storage.set(json(userProps), forKey: Engine.kUserProps)
        }
    }

    func identify(_ accountId: String, _ props: AnalyticsProperties?) {
        guard !accountId.isEmpty else { return }
        queue.async { [self] in
            externalId = String(accountId.prefix(128))
            storage.set(externalId, forKey: Engine.kExternal)
            if let props { for (k, v) in jsonObject(props) { userProps[k] = v }; storage.set(json(userProps), forKey: Engine.kUserProps) }
        }
    }

    func flush(completion: (() -> Void)? = nil) { queue.async { [self] in flushLocked(completion: completion) } }

    func optOut() {
        queue.async { [self] in
            optedOut = true; events = []
            storage.set("1", forKey: Engine.kOptOut); storage.set(nil, forKey: Engine.kQueue)
        }
    }

    func optIn() { queue.async { [self] in optedOut = false; storage.set("0", forKey: Engine.kOptOut) } }

    func reset() {
        queue.async { [self] in
            events = []; userProps = [:]; externalId = nil
            storage.set(nil, forKey: Engine.kExternal)
            userId = UUID().uuidString.lowercased()
            storage.set(json(["id": userId, "createdAt": iso(now())]), forKey: Engine.kUser)
            storage.set(nil, forKey: Engine.kUserProps); storage.set(nil, forKey: Engine.kQueue)
            newSession()
        }
    }

    func shutdown() { queue.sync { timer?.cancel(); timer = nil } }

    // MARK: internals (on queue)

    private func newSession() {
        sessionId = UUID().uuidString.lowercased()
        enqueue(name: "session_start", withSession: true)
    }

    private func enqueue(name: String, screen: String? = nil, props: [String: Any] = [:],
                         withSession: Bool = false, ts: Date? = nil) {
        guard !optedOut else { return }
        var e: [String: Any] = ["name": name, "ts": iso(ts ?? now())]
        if let screen { e["screen"] = screen }
        if withSession, let sessionId { e["sessionId"] = sessionId }
        if !props.isEmpty { e["props"] = props }
        events.append(e)
        if events.count > Engine.maxQueue { events.removeFirst(events.count - Engine.maxQueue) }
        schedulePersist()
        if events.count >= cfg.batchSize { flushLocked() }
    }

    private func schedulePersist() {
        guard !persistScheduled else { return }
        persistScheduled = true
        queue.asyncAfter(deadline: .now() + 0.8) { [self] in persistScheduled = false; persistNow() }
    }

    private func persistNow() { storage.set(json(events), forKey: Engine.kQueue) }

    private func flushLocked(completion: (() -> Void)? = nil) {
        guard !userId.isEmpty, !optedOut, !flushing, !events.isEmpty, now() >= backoffUntil else {
            completion?(); return
        }
        flushing = true
        let batch = Array(events.prefix(Engine.maxBatch))
        let d = device()
        var user: [String: Any] = ["id": userId, "props": userProps]
        if let externalId { user["externalId"] = externalId }
        if let v = d.platform { user["platform"] = v }
        if let v = d.osVersion { user["osVersion"] = v }
        if let v = cfg.appVersion ?? d.appVersion { user["appVersion"] = v }
        if let v = d.deviceModel { user["deviceModel"] = v }
        if let v = d.locale { user["locale"] = v }
        let body: [String: Any] = ["appKey": cfg.appKey, "environment": cfg.debug ? "debug" : "release",
                                   "user": user, "events": batch]
        guard let data = try? JSONSerialization.data(withJSONObject: body) else {
            flushing = false; completion?(); return
        }
        transport.post(url: cfg.endpoint, body: data) { [weak self] status in
            guard let self else { return }
            self.queue.async {
                self.flushing = false
                let retryable = status == 0 || status >= 500 || status == 429 || status == 408
                if (200..<300).contains(status) {
                    self.events.removeFirst(min(batch.count, self.events.count))
                    self.backoffUntil = .distantPast
                    self.log("sent \(batch.count)")
                    self.schedulePersist()
                    if !self.events.isEmpty { self.flushLocked(completion: completion); return }
                } else if !retryable {
                    self.events.removeFirst(min(batch.count, self.events.count)) // permanent rejection
                    self.log("dropped batch, status \(status)")
                    self.schedulePersist()
                } else {
                    self.backoffUntil = self.now().addingTimeInterval(30)
                    self.log("will retry, status \(status)")
                }
                completion?()
            }
        }
    }

    private func json(_ obj: Any) -> String? {
        guard JSONSerialization.isValidJSONObject(obj),
              let d = try? JSONSerialization.data(withJSONObject: obj) else { return nil }
        return String(data: d, encoding: .utf8)
    }
    private func decode(_ s: String?) -> Any? {
        guard let d = s?.data(using: .utf8) else { return nil }
        return try? JSONSerialization.jsonObject(with: d)
    }
}
