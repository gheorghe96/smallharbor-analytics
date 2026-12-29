import Foundation

#if canImport(StoreKit)
import StoreKit
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

@available(iOS 15.0, macOS 12.0, tvOS 15.0, *)
extension Store {
    /// One purchasable slot of an offering, with the live StoreKit product (price, title, period) attached.
    public struct Package: Identifiable, Sendable {
        public let id: String
        public let kind: PackageKind
        public let product: Product
        /// Entitlement keys this package unlocks.
        public let entitlements: [String]
        /// Credits one purchase adds (a pack, or each paid period of a subscription); 0 when it gives none.
        public let credits: Int
        /// A credit pack: a one-time purchase that can be bought again and again.
        public let isConsumable: Bool
    }

    public struct Offering: Sendable {
        public var key: String
        public var packages: [Package]
        public func package(_ kind: PackageKind) -> Package? { packages.first { $0.kind == kind } }
    }

    public struct Offerings: Sendable {
        public var current: Offering?
        public var all: [String: Offering]
    }
}

@available(iOS 15.0, macOS 12.0, tvOS 15.0, *)
public extension Store {
    /// Starts listening for transactions and keeps entitlements fresh. Call once, right after `Analytics.configure`.
    /// It validates every verified transaction with the backend (including renewals and purchases made while the
    /// app was closed), and refreshes whenever the app becomes active.
    static func start() {
        Listener.shared.start()
    }

    /// The offerings configured in the dashboard, with live prices from the App Store.
    static func offerings() async throws -> Offerings {
        let core = StoreCore.shared
        let data: Data
        do {
            data = try await core.fetchOfferings()
            core.saveOfferingsData(data)
        } catch StoreError.network {
            guard let cached = core.cachedOfferingsData() else { throw StoreError.network }
            data = cached
        }
        guard let resp = try? StoreJSON.decoder.decode(OfferingsResponse.self, from: data) else { throw StoreError.network }

        var all = resp.offerings ?? []
        if let cur = resp.current, !all.contains(where: { $0.key == cur.key }) { all.append(cur) }
        let ids = Set(all.flatMap { $0.packages.compactMap { $0.appleProductId } })
        let products = ids.isEmpty ? [] : (try await Product.products(for: Array(ids)))
        let byId = Dictionary(uniqueKeysWithValues: products.map { ($0.id, $0) })

        var learned: [String: [String]] = [:]
        func build(_ o: OfferingsResponse.Off) -> Offering {
            Offering(key: o.key, packages: o.packages.compactMap { p in
                guard let pid = p.appleProductId, let product = byId[pid] else { return nil }
                learned[pid] = p.entitlements ?? []
                return Package(id: p.id, kind: PackageKind(rawValue: p.kind) ?? .custom, product: product, entitlements: p.entitlements ?? [],
                               credits: p.credits ?? 0, isConsumable: p.consumable == true)
            })
        }
        let built = all.map(build)
        core.learn(productEntitlements: learned)
        return Offerings(current: resp.current.map(build), all: Dictionary(uniqueKeysWithValues: built.map { ($0.key, $0) }))
    }

    /// Buys a package: StoreKit purchase, then server-side validation, then `finish()`.
    /// Also reports `purchase_started`, `purchase_completed` and `purchase_cancelled` to analytics.
    /// For a credit pack (`package.isConsumable`) prefer `purchasePack`, which also reports the credits.
    static func purchase(_ package: Package) async throws -> Outcome {
        switch try await buy(package) {
        case .cancelled: return .cancelled
        case .pending: return .pending
        case .done(let ents, _, _): return .success(ents)
        }
    }

    /// Buys a credit pack. The pack is consumed (so it can be bought again) only after the backend confirmed the grant.
    /// If the backend is unreachable right after payment you get `creditsPending: true`: the purchase stays unfinished
    /// and its credits are added the next time the app starts online. Each purchase is counted once.
    static func purchasePack(_ package: Package) async throws -> PackOutcome {
        switch try await buy(package) {
        case .cancelled: return .cancelled
        case .pending: return .pending
        case .done(_, let granted, let creditsPending):
            return .success(granted: granted ?? 0, balance: StoreCore.shared.cachedCredits(), creditsPending: creditsPending)
        }
    }

    fileprivate enum Bought { case cancelled, pending, done(Entitlements, granted: Int?, creditsPending: Bool) }

    fileprivate static func buy(_ package: Package) async throws -> Bought {
        guard let ctx = Analytics.storeContext() else { throw StoreError.notConfigured }
        let props: AnalyticsProperties = ["productId": .string(package.product.id), "package": .string(package.kind.rawValue)]
        Analytics.track("purchase_started", props)

        var options: Set<Product.PurchaseOption> = []
        if let token = UUID(uuidString: ctx.userId) { options.insert(.appAccountToken(token)) }
        let result: Product.PurchaseResult
        do { result = try await package.product.purchase(options: options) }
        catch { throw StoreError.unverified }

        switch result {
        case .userCancelled:
            Analytics.track("purchase_cancelled", props)
            return .cancelled
        case .pending:
            return .pending
        case .success(let verification):
            guard case .verified(let t) = verification else { throw StoreError.unverified }
            let ents: Entitlements
            var granted: Int?
            var creditsPending = false
            do {
                let v = try await Listener.shared.validateAndFinishDetailed(verification)
                ents = v.entitlements; granted = v.granted
            } catch StoreError.network {
                // Paid, verified by StoreKit, but the backend is unreachable. The listener re-validates the (unfinished)
                // transaction on the next launch or when the connection returns. Entitlements unlock now; credits only
                // ever come from the server, so a pack just reports them as pending.
                if package.isConsumable || package.product.type == .consumable {
                    ents = StoreCore.shared.current(); granted = 0; creditsPending = true
                } else {
                    ents = StoreCore.shared.grantLocally(productId: t.productID, expiresAt: t.expirationDate)
                }
            }
            // StoreKit can hand back an old, expired transaction: do not report a purchase that unlocked nothing.
            if !package.entitlements.isEmpty && !package.entitlements.contains(where: { ents.isActive($0) }) {
                Analytics.track("purchase_failed", props.merging(["reason": .string("not_active")]) { a, _ in a })
                throw StoreError.notActive
            }
            Analytics.track("purchase_completed", props)
            return .done(ents, granted: granted, creditsPending: creditsPending)
        @unknown default:
            throw StoreError.unverified
        }
    }

    /// Re-syncs with the App Store and re-validates what the user already owns (new phone, reinstall).
    @discardableResult
    static func restore() async throws -> Entitlements {
        try await AppStore.sync()
        await Listener.shared.validateCurrentEntitlements()
        return try await refresh()
    }

    /// Asks the backend for the current entitlements. If the backend is unreachable and the cached answer has
    /// run out, StoreKit's own verified entitlements keep a paying user unlocked for up to a day.
    @discardableResult
    static func refresh() async throws -> Entitlements {
        do { return try await StoreCore.shared.refresh() }
        catch StoreError.network {
            if let local = await Listener.shared.localFallback() { return local }
            throw StoreError.network
        }
    }

    /// Links this device to your own account id, so purchases follow the account across devices.
    static func logIn(_ accountId: String) async throws {
        Analytics.identify(accountId)
        try await StoreCore.shared.login(account: accountId)
    }

    /// The user's credit wallet from the backend, or nil when this app does not use credits. If the backend is
    /// unreachable it returns the last known balance. Credits are optional: subscription-only apps never call this.
    static func credits() async throws -> Credits? {
        do { return try await StoreCore.shared.fetchCredits() }
        catch StoreError.network { return StoreCore.shared.cachedCredits() }
    }

    /// Forgets the account and starts a fresh anonymous user (also resets analytics identity).
    static func logOut() {
        StoreCore.shared.clear()
        Analytics.reset()
    }
}

// MARK: - entitlement reads (no StoreKit needed)

public extension Store {
    /// Whether the user has this entitlement right now. Instant and offline-safe: answers from the cache.
    static func isEntitled(_ key: String) -> Bool { StoreCore.shared.isEntitled(key) }

    /// The cached entitlements (empty until the first server answer, or once the cache has run out).
    static var entitlements: Entitlements { StoreCore.shared.current() }

    /// Emits the current entitlements immediately and again on every change (purchase, renewal, expiry, refund, login).
    static var entitlementUpdates: AsyncStream<Entitlements> { StoreCore.shared.updates() }

    /// The last known credit wallet, instantly and offline (nil until `credits()` or a purchase has fetched it).
    static var cachedCredits: Credits? { StoreCore.shared.cachedCredits() }

    /// Whether the last known balance covers `cost`: for showing or disabling a "Generate" button. Advisory only: the real
    /// check and the charge happen on your backend with a server key, never in the app.
    static func canAfford(_ cost: Int) -> Bool { StoreCore.shared.canAfford(cost) }

    /// Emits the current wallet immediately and again on every change (purchases, `credits()`, logIn, logOut).
    static var creditUpdates: AsyncStream<Credits?> { StoreCore.shared.creditUpdates() }
}

// MARK: - transaction listener

@available(iOS 15.0, macOS 12.0, tvOS 15.0, *)
final class Listener: @unchecked Sendable {
    static let shared = Listener()
    private let lock = NSLock()
    private var started = false
    private var seen = Set<UInt64>()
    private var observer: NSObjectProtocol?

    func start() {
        lock.lock()
        if started { lock.unlock(); return }
        started = true
        lock.unlock()

        Task.detached { [self] in
            for await result in Transaction.updates {
                _ = try? await validateAndFinish(result)
            }
        }
        Task.detached { [self] in
            await validateCurrentEntitlements()
            await validateUnfinished()
            _ = try? await Store.refresh()
        }
        #if canImport(UIKit)
        let name = UIApplication.didBecomeActiveNotification
        #elseif canImport(AppKit)
        let name = NSApplication.didBecomeActiveNotification
        #endif
        observer = NotificationCenter.default.addObserver(forName: name, object: nil, queue: nil) { _ in
            Task.detached { _ = try? await Store.refresh() }
        }
    }

    /// True only in Debug builds, for a transaction made against Xcode's local StoreKit configuration.
    static func isXcodeLocal(_ t: Transaction) -> Bool {
        #if DEBUG
        if #available(iOS 16.0, macOS 13.0, tvOS 16.0, *) { return t.environment == .xcode }
        #endif
        return false
    }

    private func markSeen(_ id: UInt64) -> Bool { lock.lock(); defer { lock.unlock() }; return seen.insert(id).inserted }
    private func unmarkSeen(_ id: UInt64) { lock.lock(); defer { lock.unlock() }; seen.remove(id) }

    /// Validates a verified transaction on the server, and only then finishes it, so a failed call is retried by StoreKit.
    func validateAndFinish(_ result: VerificationResult<Transaction>) async throws -> Store.Entitlements {
        try await validateAndFinishDetailed(result).entitlements
    }

    func validateAndFinishDetailed(_ result: VerificationResult<Transaction>) async throws -> StoreCore.Validated {
        guard case .verified(let t) = result else { throw Store.StoreError.unverified }
        let validated: StoreCore.Validated
        do {
            validated = try await StoreCore.shared.validateDetailed(signedTransaction: result.jwsRepresentation)
        } catch Store.StoreError.rejected("invalid_signature") where Listener.isXcodeLocal(t) {
            // Xcode's local StoreKit file signs with a test certificate Apple's chain does not know. For UI work in
            // Debug builds only: unlock locally and say so. Real (sandbox / production) transactions never take this path.
            print("[smallharbor] Xcode StoreKit test transaction: unlocked locally, NOT validated by the server. Use a Sandbox Apple Account to test the full flow.")
            await t.finish()
            return StoreCore.Validated(entitlements: StoreCore.shared.grantLocalTest(productId: t.productID, expiresAt: t.expirationDate), granted: nil, consumable: false)
        }
        await t.finish()   // a consumable is finished (consumed) only here, after the server confirmed the grant
        await StoreKitTracker.shared.process(t)   // revenue events, de-duplicated by transaction id
        return validated
    }

    /// Purchases StoreKit still holds as unfinished (a pack paid for while the backend was unreachable, or a crash
    /// before the answer): validated again, and finished once the server confirms. The server counts each transaction once.
    func validateUnfinished() async {
        for await result in Transaction.unfinished {
            guard case .verified(let t) = result, markSeen(t.id) else { continue }
            if (try? await validateAndFinishDetailed(result)) == nil { unmarkSeen(t.id) }
        }
    }

    /// Binds everything the user currently owns to this user (existing subscribers, restores, a new device).
    func validateCurrentEntitlements() async {
        for await result in Transaction.currentEntitlements {
            guard case .verified(let t) = result else { continue }
            guard markSeen(t.id) else { continue }
            if (try? await validateAndFinish(result)) == nil { unmarkSeen(t.id) }   // try again next time
        }
    }

    /// Backend unreachable: what StoreKit itself says the user owns, mapped through the last known catalog.
    func localFallback() async -> Store.Entitlements? {
        let map = StoreCore.shared.productEntitlements
        guard !map.isEmpty else { return nil }
        var granted: Store.Entitlements?
        for await result in Transaction.currentEntitlements {
            guard case .verified(let t) = result, t.revocationDate == nil,
                  t.expirationDate.map({ $0 > Date() }) ?? true, map[t.productID] != nil else { continue }
            granted = StoreCore.shared.grantLocally(productId: t.productID, expiresAt: t.expirationDate)
        }
        return granted
    }
}
#endif
