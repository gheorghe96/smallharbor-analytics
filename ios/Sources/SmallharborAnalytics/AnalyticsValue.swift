import Foundation

/// A property value. Use literals: `["plan": "annual", "players": 10, "paid": true]`.
public enum AnalyticsValue: Equatable, Sendable,
    ExpressibleByStringLiteral, ExpressibleByIntegerLiteral,
    ExpressibleByFloatLiteral, ExpressibleByBooleanLiteral, ExpressibleByNilLiteral {
    case string(String)
    case int(Int)
    case double(Double)
    case bool(Bool)
    case null

    public init(stringLiteral value: String) { self = .string(value) }
    public init(integerLiteral value: Int) { self = .int(value) }
    public init(floatLiteral value: Double) { self = .double(value) }
    public init(booleanLiteral value: Bool) { self = .bool(value) }
    public init(nilLiteral: ()) { self = .null }

    var json: Any {
        switch self {
        case .string(let v): return v
        case .int(let v): return v
        case .double(let v): return v
        case .bool(let v): return v
        case .null: return NSNull()
        }
    }
}

public typealias AnalyticsProperties = [String: AnalyticsValue]

func jsonObject(_ props: AnalyticsProperties?) -> [String: Any] {
    guard let props else { return [:] }
    return props.mapValues { $0.json }
}
