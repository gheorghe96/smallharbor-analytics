import Foundation

struct StoreContext: Sendable {
    var appKey: String
    var baseURL: URL          // .../functions/v1/sdk
    var debug: Bool
    var userId: String        // anonymous device user (also the StoreKit appAccountToken)
    var account: String?      // the developer's own account id, after logIn
}

/// Smallharbor Purchases: offerings, purchases and entitlements ("is this user pro?").
///
///     Analytics.configure(appKey: "shk_...", endpoint: "https://<project>.supabase.co/functions/v1/ingest")
///     Store.start()
///     let offerings = try await Store.offerings()
///     let outcome = try await Store.purchase(offerings.current!.package(.annual)!)
///     if Store.isEntitled("pro") { ... }
public enum Store {
    /// One entitlement a user currently has.
    public struct EntitlementInfo: Codable, Equatable, Sendable {
        public var isActive: Bool
        public var productId: String
        public var expiresAt: Date?          // nil = lifetime
        public var willRenew: Bool
        public var isTrial: Bool

        enum CodingKeys: String, CodingKey { case isActive = "active", productId, expiresAt, willRenew, isTrial }

        public init(isActive: Bool, productId: String, expiresAt: Date?, willRenew: Bool, isTrial: Bool) {
            self.isActive = isActive; self.productId = productId; self.expiresAt = expiresAt
            self.willRenew = willRenew; self.isTrial = isTrial
        }
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            isActive = try c.decodeIfPresent(Bool.self, forKey: .isActive) ?? true
            productId = try c.decode(String.self, forKey: .productId)
            expiresAt = try c.decodeIfPresent(Date.self, forKey: .expiresAt)
            willRenew = try c.decodeIfPresent(Bool.self, forKey: .willRenew) ?? false
            isTrial = try c.decodeIfPresent(Bool.self, forKey: .isTrial) ?? false
        }
    }

    /// All entitlements of the current user, keyed by entitlement key (e.g. "pro").
    public struct Entitlements: Codable, Equatable, Sendable {
        public var all: [String: EntitlementInfo]
        public init(all: [String: EntitlementInfo] = [:]) { self.all = all }

        /// Whether `key` is active right now (an entitlement whose end date has passed is not).
        public func isActive(_ key: String, at date: Date = Date()) -> Bool {
            guard let e = all[key], e.isActive else { return false }
            return e.expiresAt.map { $0 > date } ?? true
        }
        public var activeKeys: [String] { all.keys.filter { isActive($0) }.sorted() }
    }

    public enum PackageKind: String, Codable, Sendable {
        case weekly, monthly
        case twoMonth = "two_month", threeMonth = "three_month", sixMonth = "six_month"
        case annual, lifetime, custom
    }

    public enum Outcome: Sendable {
        case success(Entitlements)
        case cancelled
        /// Waiting for approval (Ask to Buy, SCA). The entitlement arrives through `entitlementUpdates`.
        case pending
    }

    /// A user's credit wallet. Spent in this order: subscription, extra, bonus.
    public struct Credits: Codable, Equatable, Sendable {
        /// Credits from the active subscription. They end with it.
        public var subscription: Int
        /// Credits from bought packs. They do not expire.
        public var extra: Int
        /// Credits you gave (promotions, support).
        public var bonus: Int
        public var total: Int
        /// When the subscription credits end, if they do.
        public var nextExpiry: Date?
        public init(subscription: Int = 0, extra: Int = 0, bonus: Int = 0, total: Int? = nil, nextExpiry: Date? = nil) {
            self.subscription = subscription; self.extra = extra; self.bonus = bonus
            self.total = total ?? (subscription + extra + bonus); self.nextExpiry = nextExpiry
        }
    }

    /// The result of buying a credit pack.
    public enum PackOutcome: Sendable {
        /// Paid. `granted` is what the purchase added; `balance` the wallet afterwards. `creditsPending` means the backend
        /// could not be reached: the credits are added the next time the app starts online (each purchase counts once).
        case success(granted: Int, balance: Credits?, creditsPending: Bool)
        case cancelled
        /// Waiting for approval (Ask to Buy). The credits arrive later; `creditUpdates` reports them.
        case pending
    }

    public enum StoreError: Error, Equatable, Sendable {
        case notConfigured            // call Analytics.configure first
        case noProduct(String)        // the store does not know this product id
        case network
        case rejected(String)         // the server refused the transaction (wrong app, bad signature, ...)
        case unverified               // StoreKit could not verify the transaction
        case unsupported              // OS too old for StoreKit 2
        case notActive                // the store accepted the purchase but the package's entitlement is not active (e.g. an old expired transaction came back)
    }
}

// MARK: wire format

struct OfferingsResponse: Decodable {
    struct Pkg: Decodable {
        var id: String; var kind: String; var appleProductId: String?; var googleProductId: String?; var entitlements: [String]?
        var credits: Int?; var consumable: Bool?
    }
    struct Off: Decodable { var key: String; var packages: [Pkg] }
    var current: Off?
    var offerings: [Off]?
}

struct EntitlementsResponse: Decodable {
    var entitlements: [String: Store.EntitlementInfo]
    var cacheUntil: Date
    var serverTime: Date?
}

/// What `validate` adds on top of the entitlements when the app uses credits.
struct ValidateExtras: Decodable {
    var credits: Store.Credits?
    var grantedCredits: Int?
    var consumable: Bool?
}

struct CreditsResponse: Decodable {
    var enabled: Bool
    var credits: Store.Credits?
}

/// The cached wallet, remembered between launches so `canAfford` answers instantly and offline.
struct WalletCache: Codable, Equatable {
    var userId: String
    var account: String?
    var balance: Store.Credits
}

enum StoreJSON {
    private static func parse(_ s: String) -> Date? {
        // Postgres can emit microseconds; ISO8601DateFormatter only copes with milliseconds.
        let trimmed = s.replacingOccurrences(of: #"(\.\d{3})\d+"#, with: "$1", options: .regularExpression)
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = f.date(from: trimmed) { return d }
        f.formatOptions = [.withInternetDateTime]
        return f.date(from: trimmed)
    }

    static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .custom { dec in
            let s = try dec.singleValueContainer().decode(String.self)
            guard let date = parse(s) else {
                throw DecodingError.dataCorrupted(.init(codingPath: dec.codingPath, debugDescription: "bad date \(s)"))
            }
            return date
        }
        return d
    }()

    static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .custom { date, enc in
            let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            var c = enc.singleValueContainer(); try c.encode(f.string(from: date))
        }
        return e
    }()
}

/// What the device remembers between launches, so `isEntitled` answers instantly and offline.
struct StoreSnapshot: Codable, Equatable {
    var userId: String
    var account: String?
    var entitlements: Store.Entitlements
    var cacheUntil: Date
    /// product id -> entitlement keys, learned from offerings, to work out what a purchase unlocks offline.
    var productEntitlements: [String: [String]] = [:]

    /// Trusted only while it belongs to this user and has not outlived the server's deadline.
    func isUsable(userId: String, account: String?, now: Date) -> Bool {
        self.userId == userId && self.account == account && now < cacheUntil
    }
}
