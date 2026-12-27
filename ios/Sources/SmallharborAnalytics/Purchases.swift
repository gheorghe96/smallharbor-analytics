import Foundation

enum PurchaseKind: String {
    case purchase, renewal, trialStarted = "trial_started", refund, cancel
}

/// A money event. Amounts are in the purchase currency (e.g. 29.99 + "EUR"); the dashboard converts to approximate USD.
public struct PurchaseInfo: Sendable {
    /// Store product id, e.g. "pro_yearly".
    public var productId: String
    /// Price paid in `currency`. 0 for a free trial.
    public var amount: Double
    /// ISO 4217 code, e.g. "USD".
    public var currency: String
    /// Store transaction id. Strongly recommended: the same transaction is never counted twice.
    public var transactionId: String?
    /// "week" | "month" | "year" | "lifetime" | "consumable" or your own label.
    public var period: String?
    /// Subscriptions: the id of the first transaction of this subscription (StoreKit `originalID`).
    /// Every renewal carries the same one, which is how renewals are tied to one subscription row.
    public var originalTransactionId: String?
    /// Subscriptions: when the paid-for period ends. The backend expires the subscription after this date.
    public var expiresAt: Date?
    /// Subscriptions: whether it renews automatically (false = the user cancelled but it is still active until `expiresAt`).
    public var autoRenew: Bool?
    /// Extra properties kept on the event.
    public var extra: AnalyticsProperties

    public init(productId: String, amount: Double = 0, currency: String = "USD",
                transactionId: String? = nil, period: String? = nil,
                originalTransactionId: String? = nil, expiresAt: Date? = nil, autoRenew: Bool? = nil,
                extra: AnalyticsProperties = [:]) {
        self.productId = productId; self.amount = amount; self.currency = currency
        self.transactionId = transactionId; self.period = period
        self.originalTransactionId = originalTransactionId; self.expiresAt = expiresAt; self.autoRenew = autoRenew
        self.extra = extra
    }

    var properties: AnalyticsProperties {
        var p = extra
        p["productId"] = .string(productId)
        p["amount"] = .double(amount)
        p["currency"] = .string(currency)
        if let transactionId { p["transactionId"] = .string(transactionId) }
        if let period { p["period"] = .string(period) }
        if let originalTransactionId { p["originalTransactionId"] = .string(originalTransactionId) }
        if let expiresAt { p["expiresAt"] = .string(ISO8601DateFormatter().string(from: expiresAt)) }
        if let autoRenew { p["autoRenew"] = .bool(autoRenew) }
        return p
    }
}

#if canImport(StoreKit)
import StoreKit

@available(iOS 15.0, macOS 12.0, tvOS 15.0, *)
public extension Analytics {
    /// Automatic revenue tracking for apps that use StoreKit 2 directly: records purchases, free trials,
    /// renewals and refunds from `Transaction.updates` and the current entitlements. Call once after `configure`.
    /// Don't use it together with RevenueCat's own tracking for the same purchases (duplicates are ignored by
    /// transaction id, but you'd see two sources). Never calls `finish()`; your app stays in control of that.
    static func trackStoreKitTransactions() { StoreKitTracker.shared.start() }

    /// Records one verified StoreKit 2 transaction (purchase, trial, renewal or refund) and keeps the subscription
    /// row current. Use this instead of `trackStoreKitTransactions()` when your app already listens to
    /// `Transaction.updates` itself (only one place should consume that stream): call it for each verified
    /// transaction from `Product.purchase()`, from `Transaction.updates` and from `Transaction.currentEntitlements`
    /// at launch. Safe to call repeatedly: a transaction is only reported once.
    static func record(_ transaction: Transaction) {
        Task.detached { await StoreKitTracker.shared.process(transaction) }
    }

    /// Reports subscriptions that have ended: for each product id, looks at the latest transaction and, if it is an
    /// auto-renewable subscription whose end date has passed (and was not refunded), tells the backend so the
    /// dashboard shows it as expired immediately. Call it at launch and after `Transaction.currentEntitlements`.
    static func checkExpirations(productIDs: [String]) {
        Task.detached { await StoreKitTracker.shared.checkExpirations(productIDs: productIDs) }
    }
}

@available(iOS 15.0, macOS 12.0, tvOS 15.0, *)
final class StoreKitTracker: @unchecked Sendable {
    static let shared = StoreKitTracker()
    private let lock = NSLock()
    private var tasks: [Task<Void, Never>] = []
    private let seenKey = "smallharbor.storekit.seen"

    func start() {
        lock.lock(); defer { lock.unlock() }
        guard tasks.isEmpty else { return }
        tasks.append(Task.detached { [self] in
            for await result in Transaction.updates { handle(result) }
        })
        tasks.append(Task.detached { [self] in
            for await result in Transaction.currentEntitlements { handle(result) }
        })
    }

    private func handle(_ result: VerificationResult<Transaction>) {
        guard case .verified(let t) = result else { return }
        Task.detached { [self] in await process(t) }
    }

    private func firstTime(_ key: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        let defaults = UserDefaults.standard
        var seen = defaults.stringArray(forKey: seenKey) ?? []
        guard !seen.contains(key) else { return false }
        seen.append(key)
        defaults.set(Array(seen.suffix(500)), forKey: seenKey)
        return true
    }

    func checkExpirations(productIDs: [String]) async {
        for id in productIDs {
            guard let result = await Transaction.latest(for: id), case .verified(let t) = result,
                  t.productType == .autoRenewable, t.revocationDate == nil,
                  let end = t.expirationDate, end < Date(),
                  firstTime("\(t.id):expired") else { continue }
            Analytics.subscriptionExpired(PurchaseInfo(
                productId: t.productID, transactionId: String(t.id),
                originalTransactionId: String(t.originalID), expiresAt: end, autoRenew: false))
        }
    }

    func process(_ t: Transaction) async {
        let kind: PurchaseKind
        if t.revocationDate != nil { kind = .refund }
        else if t.originalID != t.id { kind = .renewal }
        else if t.offerType == .introductory && (t.price ?? 0) == 0 { kind = .trialStarted }
        else { kind = .purchase }

        let currency: String?
        if #available(iOS 16.0, macOS 13.0, tvOS 16.0, *) { currency = t.currency?.identifier } else { currency = t.currencyCode }
        var period: String
        switch t.productType {
        case .autoRenewable: period = "subscription"
        case .nonConsumable: period = "lifetime"
        case .consumable: period = "consumable"
        case .nonRenewable: period = "non_renewing"
        default: period = "other"
        }
        var autoRenew: Bool?
        if t.productType == .autoRenewable, let product = try? await Product.products(for: [t.productID]).first,
           let sub = product.subscription {
            let v = sub.subscriptionPeriod.value
            switch sub.subscriptionPeriod.unit {
            case .day: period = v == 7 ? "week" : "\(v)_days"
            case .week: period = v == 1 ? "week" : "\(v)_weeks"
            case .month: period = v == 1 ? "month" : (v == 12 ? "year" : "\(v)_months")
            case .year: period = "year"
            @unknown default: break
            }
            if let statuses = try? await sub.status,
               let st = statuses.first(where: { $0.transaction.unsafePayloadValue.productID == t.productID }) ?? statuses.first,
               case .verified(let renewal) = st.renewalInfo {
                autoRenew = renewal.willAutoRenew
            }
        }
        let info = PurchaseInfo(
            productId: t.productID, amount: NSDecimalNumber(decimal: t.price ?? 0).doubleValue,
            currency: currency ?? "USD", transactionId: String(t.id), period: period,
            originalTransactionId: String(t.originalID), expiresAt: t.expirationDate, autoRenew: autoRenew)

        // The server only accepts event times from the last 7 days. Older transactions (found when the SDK is
        // first added to an app that already has subscribers) must not be booked as new revenue: they only
        // create or refresh the subscription row.
        let recent = t.purchaseDate > Date().addingTimeInterval(-6 * 24 * 3600)
        if kind != .refund, !recent {
            if firstTime("\(t.id):sync") { Analytics.subscriptionSync(info, startedAt: t.originalPurchaseDate) }
            return
        }
        if kind == .refund, !recent { return }
        if firstTime("\(t.id):\(kind.rawValue)") {
            switch kind {
            case .purchase: Analytics.purchase(info)
            case .renewal: Analytics.renewal(info)
            case .trialStarted: Analytics.trialStarted(info)
            case .refund: Analytics.refund(info)
            case .cancel: Analytics.cancelSubscription(info)
            }
        }
        // Auto-renew switched off while still active: one cancel event per subscription.
        if autoRenew == false, kind != .refund, firstTime("\(t.originalID):cancel") {
            Analytics.cancelSubscription(info)
        }
    }
}
#endif
