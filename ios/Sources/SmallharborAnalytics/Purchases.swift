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
    /// Extra properties kept on the event.
    public var extra: AnalyticsProperties

    public init(productId: String, amount: Double = 0, currency: String = "USD",
                transactionId: String? = nil, period: String? = nil, extra: AnalyticsProperties = [:]) {
        self.productId = productId; self.amount = amount; self.currency = currency
        self.transactionId = transactionId; self.period = period; self.extra = extra
    }

    var properties: AnalyticsProperties {
        var p = extra
        p["productId"] = .string(productId)
        p["amount"] = .double(amount)
        p["currency"] = .string(currency)
        if let transactionId { p["transactionId"] = .string(transactionId) }
        if let period { p["period"] = .string(period) }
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
        let kind: PurchaseKind
        if t.revocationDate != nil { kind = .refund }
        else if t.originalID != t.id { kind = .renewal }
        else if t.offerType == .introductory && (t.price ?? 0) == 0 { kind = .trialStarted }
        else { kind = .purchase }

        let key = "\(t.id):\(kind.rawValue)"
        let defaults = UserDefaults.standard
        var seen = defaults.stringArray(forKey: seenKey) ?? []
        guard !seen.contains(key) else { return }
        seen.append(key)
        defaults.set(Array(seen.suffix(500)), forKey: seenKey)

        let currency: String?
        if #available(iOS 16.0, macOS 13.0, tvOS 16.0, *) { currency = t.currency?.identifier } else { currency = t.currencyCode }
        let period: String
        switch t.productType {
        case .autoRenewable: period = "subscription"
        case .nonConsumable: period = "lifetime"
        case .consumable: period = "consumable"
        case .nonRenewable: period = "non_renewing"
        default: period = "other"
        }
        let info = PurchaseInfo(productId: t.productID, amount: NSDecimalNumber(decimal: t.price ?? 0).doubleValue,
                                currency: currency ?? "USD", transactionId: String(t.id), period: period)
        switch kind {
        case .purchase: Analytics.purchase(info)
        case .renewal: Analytics.renewal(info)
        case .trialStarted: Analytics.trialStarted(info)
        case .refund: Analytics.refund(info)
        case .cancel: Analytics.cancelSubscription(info)
        }
    }
}
#endif
