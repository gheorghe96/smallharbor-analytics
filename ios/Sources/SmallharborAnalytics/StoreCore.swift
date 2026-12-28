import Foundation

/// Everything about purchases that does not need StoreKit: talking to the backend, the on-device cache, and the
/// stream of entitlement changes. Kept separate so it can be unit tested without a store.
final class StoreCore: @unchecked Sendable {
    static let shared = StoreCore(api: URLSessionStoreAPI(), storage: UserDefaultsStorage(),
                                  context: { Analytics.storeContext() }, now: Date.init)

    static let kSnapshot = "smallharbor.store.snapshot"
    static let kOfferings = "smallharbor.store.offerings"
    /// An optimistic (offline) grant is trusted for at most this long.
    static let localGrace: TimeInterval = 24 * 3600

    private let api: StoreAPI
    private let storage: AnalyticsStorage
    private let context: () -> StoreContext?
    private let now: () -> Date
    private let lock = NSLock()
    private var snapshot: StoreSnapshot?
    private var loaded = false
    private var streams: [UUID: AsyncStream<Store.Entitlements>.Continuation] = [:]
    /// Debug-only: entitlements from Xcode's local StoreKit test transactions (never validated by the server).
    private var overlay: [String: Store.EntitlementInfo] = [:]

    init(api: StoreAPI, storage: AnalyticsStorage, context: @escaping () -> StoreContext?, now: @escaping () -> Date) {
        self.api = api; self.storage = storage; self.context = context; self.now = now
    }

    // MARK: reading

    private func loadLocked() {
        guard !loaded else { return }
        loaded = true
        if let raw = storage.string(forKey: Self.kSnapshot), let d = raw.data(using: .utf8) {
            snapshot = try? StoreJSON.decoder.decode(StoreSnapshot.self, from: d)
        }
    }

    /// Entitlements to trust right now: the cached answer, if it belongs to this user and has not outlived the server's deadline.
    func current() -> Store.Entitlements {
        guard let ctx = context() else { return Store.Entitlements() }
        lock.lock(); defer { lock.unlock() }
        loadLocked()
        guard let s = snapshot, s.isUsable(userId: ctx.userId, account: ctx.account, now: now()) else { return Store.Entitlements() }
        return s.entitlements
    }

    func isEntitled(_ key: String) -> Bool { current().isActive(key, at: now()) }

    var productEntitlements: [String: [String]] {
        lock.lock(); defer { lock.unlock() }
        loadLocked()
        return snapshot?.productEntitlements ?? [:]
    }

    func cachedOfferingsData() -> Data? { storage.string(forKey: Self.kOfferings)?.data(using: .utf8) }
    func saveOfferingsData(_ d: Data) { storage.set(String(data: d, encoding: .utf8), forKey: Self.kOfferings) }

    // MARK: server calls

    private func requireContext() throws -> StoreContext {
        guard let ctx = context() else { throw Store.StoreError.notConfigured }
        return ctx
    }

    private func fail(_ status: Int, _ data: Data) -> Store.StoreError {
        if status == 0 || status >= 500 || status == 429 || status == 408 { return .network }
        let msg = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["error"] as? String
        return .rejected(msg ?? "http_\(status)")
    }

    func fetchOfferings() async throws -> Data {
        let ctx = try requireContext()
        let r = await api.post("offerings", body: [:], ctx: ctx)
        guard (200..<300).contains(r.status) else { throw fail(r.status, r.data) }
        return r.data
    }

    @discardableResult
    func refresh() async throws -> Store.Entitlements {
        let ctx = try requireContext()
        let r = await api.post("entitlements", body: [:], ctx: ctx)
        guard (200..<300).contains(r.status) else { throw fail(r.status, r.data) }
        return try accept(r.data, ctx: ctx)
    }

    func login(account: String) async throws {
        let ctx = try requireContext()
        var c = ctx; c.account = account
        let r = await api.post("login", body: [:], ctx: c)
        guard (200..<300).contains(r.status) else { throw fail(r.status, r.data) }
        _ = try accept(r.data, ctx: c)
    }

    /// Sends a StoreKit-verified, Apple-signed transaction for server-side validation.
    @discardableResult
    func validate(signedTransaction: String) async throws -> Store.Entitlements {
        let ctx = try requireContext()
        let r = await api.post("validate", body: ["signedTransaction": signedTransaction], ctx: ctx)
        guard (200..<300).contains(r.status) else { throw fail(r.status, r.data) }
        return try accept(r.data, ctx: ctx)
    }

    private func accept(_ data: Data, ctx: StoreContext) throws -> Store.Entitlements {
        guard let resp = try? StoreJSON.decoder.decode(EntitlementsResponse.self, from: data) else { throw Store.StoreError.network }
        // The server answers for the user in the request; ignore it if the user changed while it was in flight.
        guard context()?.userId == ctx.userId else { return Store.Entitlements() }
        lock.lock()
        var ents = Store.Entitlements(all: resp.entitlements)
        for (k, v) in overlay where ents.all[k] == nil && (v.expiresAt.map { $0 > now() } ?? true) { ents.all[k] = v }
        loadLocked()
        snapshot = StoreSnapshot(userId: ctx.userId, account: ctx.account, entitlements: ents, cacheUntil: resp.cacheUntil,
                                 productEntitlements: snapshot?.productEntitlements ?? [:])
        persistLocked()
        let subs = Array(streams.values)
        lock.unlock()
        subs.forEach { $0.yield(ents) }
        return ents
    }

    // MARK: local knowledge

    func learn(productEntitlements map: [String: [String]]) {
        guard !map.isEmpty else { return }
        lock.lock(); defer { lock.unlock() }
        loadLocked()
        guard var s = snapshot else {
            if let ctx = context() {
                snapshot = StoreSnapshot(userId: ctx.userId, account: ctx.account, entitlements: Store.Entitlements(),
                                         cacheUntil: now(), productEntitlements: map)
                persistLocked()
            }
            return
        }
        s.productEntitlements.merge(map) { _, new in new }
        snapshot = s
        persistLocked()
    }

    /// Offline / server-unreachable: StoreKit already verified this transaction on the device, so unlock what the
    /// product grants for a short while. The next successful server answer replaces it.
    @discardableResult
    func grantLocally(productId: String, expiresAt: Date?) -> Store.Entitlements {
        guard let ctx = context() else { return Store.Entitlements() }
        lock.lock()
        loadLocked()
        let keys = snapshot?.productEntitlements[productId] ?? []
        var ents = (snapshot?.userId == ctx.userId ? snapshot?.entitlements : nil) ?? Store.Entitlements()
        for k in keys {
            ents.all[k] = Store.EntitlementInfo(isActive: true, productId: productId, expiresAt: expiresAt, willRenew: true, isTrial: false)
        }
        let until = min(expiresAt ?? .distantFuture, now().addingTimeInterval(Self.localGrace))
        snapshot = StoreSnapshot(userId: ctx.userId, account: ctx.account, entitlements: ents, cacheUntil: until,
                                 productEntitlements: snapshot?.productEntitlements ?? [:])
        persistLocked()
        let subs = Array(streams.values)
        lock.unlock()
        subs.forEach { $0.yield(ents) }
        return ents
    }

    /// Debug builds only, for Xcode's local StoreKit file: unlock what the product grants and keep it unlocked across
    /// server refreshes for this run. Only reachable when the transaction's environment is `.xcode`.
    @discardableResult
    func grantLocalTest(productId: String, expiresAt: Date?) -> Store.Entitlements {
        lock.lock()
        loadLocked()
        for k in snapshot?.productEntitlements[productId] ?? [] {
            overlay[k] = Store.EntitlementInfo(isActive: true, productId: productId, expiresAt: expiresAt, willRenew: true, isTrial: false)
        }
        lock.unlock()
        return grantLocally(productId: productId, expiresAt: expiresAt)
    }

    func clear() {
        lock.lock()
        loadLocked()
        overlay = [:]
        snapshot = nil
        storage.set(nil, forKey: Self.kSnapshot)
        let subs = Array(streams.values)
        lock.unlock()
        subs.forEach { $0.yield(Store.Entitlements()) }
    }

    // MARK: updates

    func updates() -> AsyncStream<Store.Entitlements> {
        AsyncStream { continuation in
            let id = UUID()
            lock.lock(); streams[id] = continuation; lock.unlock()
            continuation.onTermination = { [weak self] _ in
                self?.lock.lock(); self?.streams[id] = nil; self?.lock.unlock()
            }
            continuation.yield(current())
        }
    }

    private func persistLocked() {
        guard let s = snapshot, let d = try? StoreJSON.encoder.encode(s) else { return }
        storage.set(String(data: d, encoding: .utf8), forKey: Self.kSnapshot)
    }
}
