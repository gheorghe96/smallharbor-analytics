import Foundation

/// Everything about purchases that does not need StoreKit: talking to the backend, the on-device cache, and the
/// stream of entitlement changes. Kept separate so it can be unit tested without a store.
final class StoreCore: @unchecked Sendable {
    static let shared = StoreCore(api: URLSessionStoreAPI(), storage: UserDefaultsStorage(),
                                  context: { Analytics.storeContext() }, now: Date.init)

    static let kSnapshot = "smallharbor.store.snapshot"
    static let kOfferings = "smallharbor.store.offerings"
    static let kCredits = "smallharbor.store.credits"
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
    private var wallet: WalletCache?
    private var walletLoaded = false
    private var creditStreams: [UUID: AsyncStream<Store.Credits?>.Continuation] = [:]

    /// What one validated purchase came back with.
    struct Validated { var entitlements: Store.Entitlements; var granted: Int?; var consumable: Bool }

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
        // The account's wallet may differ from the device's: show the right one (only for apps that use credits).
        if hasWallet { _ = try? await fetchCredits() } else { creditStreamsYield(nil) }
    }

    private func creditStreamsYield(_ c: Store.Credits?) {
        lock.lock(); let subs = Array(creditStreams.values); lock.unlock()
        subs.forEach { $0.yield(c) }
    }

    /// Sends a StoreKit-verified, Apple-signed transaction for server-side validation.
    @discardableResult
    func validate(signedTransaction: String) async throws -> Store.Entitlements {
        try await validateDetailed(signedTransaction: signedTransaction).entitlements
    }

    /// Like `validate`, and also reports the credits the purchase added and whether the server treats it as a pack.
    func validateDetailed(signedTransaction: String) async throws -> Validated {
        let ctx = try requireContext()
        let r = await api.post("validate", body: ["signedTransaction": signedTransaction], ctx: ctx)
        guard (200..<300).contains(r.status) else { throw fail(r.status, r.data) }
        let ents = try accept(r.data, ctx: ctx)
        let extras = try? StoreJSON.decoder.decode(ValidateExtras.self, from: r.data)
        if let balance = extras?.credits { setWallet(balance, ctx: ctx) }
        return Validated(entitlements: ents, granted: extras?.grantedCredits, consumable: extras?.consumable == true)
    }

    // MARK: credits (wallet)

    private func loadWalletLocked() {
        guard !walletLoaded else { return }
        walletLoaded = true
        if let raw = storage.string(forKey: Self.kCredits), let d = raw.data(using: .utf8) {
            wallet = try? StoreJSON.decoder.decode(WalletCache.self, from: d)
        }
    }

    /// The last known balance for this user, instantly and offline.
    func cachedCredits() -> Store.Credits? {
        guard let ctx = context() else { return nil }
        lock.lock(); defer { lock.unlock() }
        loadWalletLocked()
        guard let w = wallet, w.userId == ctx.userId, w.account == ctx.account else { return nil }
        return w.balance
    }

    func canAfford(_ cost: Int) -> Bool {
        guard cost >= 0, let c = cachedCredits() else { return false }
        return c.total >= cost
    }

    private func setWallet(_ balance: Store.Credits?, ctx: StoreContext) {
        guard context()?.userId == ctx.userId, context()?.account == ctx.account else { return }
        lock.lock()
        loadWalletLocked()
        wallet = balance.map { WalletCache(userId: ctx.userId, account: ctx.account, balance: $0) }
        if let w = wallet, let d = try? StoreJSON.encoder.encode(w) { storage.set(String(data: d, encoding: .utf8), forKey: Self.kCredits) }
        else { storage.set(nil, forKey: Self.kCredits) }
        let subs = Array(creditStreams.values)
        lock.unlock()
        subs.forEach { $0.yield(balance) }
    }

    /// Fetches the wallet. Nil when the app does not use credits.
    func fetchCredits() async throws -> Store.Credits? {
        let ctx = try requireContext()
        let r = await api.post("credits", body: [:], ctx: ctx)
        guard (200..<300).contains(r.status) else { throw fail(r.status, r.data) }
        guard let resp = try? StoreJSON.decoder.decode(CreditsResponse.self, from: r.data) else { throw Store.StoreError.network }
        let balance = resp.enabled ? resp.credits : nil
        setWallet(balance, ctx: ctx)
        return balance
    }

    var hasWallet: Bool { cachedCredits() != nil }

    func creditUpdates() -> AsyncStream<Store.Credits?> {
        AsyncStream { continuation in
            let id = UUID()
            lock.lock(); creditStreams[id] = continuation; lock.unlock()
            continuation.onTermination = { [weak self] _ in
                self?.lock.lock(); self?.creditStreams[id] = nil; self?.lock.unlock()
            }
            continuation.yield(cachedCredits())
        }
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
        wallet = nil; walletLoaded = true
        storage.set(nil, forKey: Self.kCredits)
        let subs = Array(streams.values)
        let csubs = Array(creditStreams.values)
        lock.unlock()
        subs.forEach { $0.yield(Store.Entitlements()) }
        csubs.forEach { $0.yield(nil) }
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
