import Foundation

/// What a field of the project can hold: whatever JSON can, so a field a
/// newer Markery added is kept as it was.
public enum Value: Hashable, Sendable {
    case null
    case bool(Bool)
    case int(Int64)
    case double(Double)
    case string(String)
    case array([Value])
    case object([String: Value])

    /// From what `JSONSerialization` reads.
    init(json: Any) {
        switch json {
        case let text as String: self = .string(text)
        case let number as NSNumber:
            if CFGetTypeID(number) == CFBooleanGetTypeID() {
                self = .bool(number.boolValue)
            } else if CFNumberIsFloatType(number) {
                self = .double(number.doubleValue)
            } else {
                self = .int(number.int64Value)
            }
        case let list as [Any]: self = .array(list.map(Value.init(json:)))
        case let object as [String: Any]: self = .object(object.mapValues(Value.init(json:)))
        default: self = .null
        }
    }

    var json: Any {
        switch self {
        case .null: NSNull()
        case .bool(let value): value
        case .int(let value): value
        case .double(let value): value
        case .string(let value): value
        case .array(let list): list.map(\.json)
        case .object(let object): object.mapValues(\.json)
        }
    }

    init?(line: Data) {
        guard let json = try? JSONSerialization.jsonObject(with: line, options: .fragmentsAllowed) else { return nil }
        self.init(json: json)
    }

    /// On one line. Fails for a number JSON has no way to write, such as infinity.
    func line() throws -> Data {
        guard JSONSerialization.isValidJSONObject([json]) else { throw ProjectError.cannotBeWritten }
        return try JSONSerialization.data(
            withJSONObject: json, options: [.sortedKeys, .withoutEscapingSlashes, .fragmentsAllowed])
    }
}

extension Value {
    /// From JSON, or nil if it isn't.
    public init?(data: Data) { self.init(line: data) }
    public func data() throws -> Data { try line() }
}

extension Value: ExpressibleByStringLiteral, ExpressibleByBooleanLiteral, ExpressibleByIntegerLiteral,
    ExpressibleByFloatLiteral, ExpressibleByArrayLiteral,
    ExpressibleByDictionaryLiteral
{
    public init(stringLiteral value: String) { self = .string(value) }
    public init(booleanLiteral value: Bool) { self = .bool(value) }
    public init(integerLiteral value: Int64) { self = .int(value) }
    public init(floatLiteral value: Double) { self = .double(value) }
    public init(arrayLiteral values: Value...) { self = .array(values) }
    public init(dictionaryLiteral fields: (String, Value)...) {
        self = .object(Dictionary(fields) { _, last in last })
    }
}

/// A Swift type that a field can be read as.
public protocol FieldValue: Sendable {
    init?(field: Value)
    var field: Value { get }
}

extension String: FieldValue {
    public init?(field: Value) {
        guard case .string(let value) = field else { return nil }
        self = value
    }
    public var field: Value { .string(self) }
}

extension Bool: FieldValue {
    public init?(field: Value) {
        guard case .bool(let value) = field else { return nil }
        self = value
    }
    public var field: Value { .bool(self) }
}

extension Int: FieldValue {
    public init?(field: Value) {
        guard case .int(let value) = field else { return nil }
        self.init(value)
    }
    public var field: Value { .int(Int64(self)) }
}

extension Double: FieldValue {
    /// A whole number too, as JSON may write 120.0 as 120.
    public init?(field: Value) {
        switch field {
        case .double(let value): self = value
        case .int(let value): self.init(value)
        default: return nil
        }
    }
    public var field: Value { .double(self) }
}

extension Array: FieldValue where Element: FieldValue {
    /// Nil unless they all can be.
    public init?(field: Value) {
        guard case .array(let values) = field else { return nil }
        let read = values.compactMap(Element.init(field:))
        guard read.count == values.count else { return nil }
        self = read
    }
    public var field: Value { .array(map(\.field)) }
}

extension Ticks: FieldValue {
    public init?(field: Value) {
        guard case .int(let value) = field else { return nil }
        self.init(value)
    }
    public var field: Value { .int(value) }
}

extension TimecodeRate: FieldValue {
    private static let names: [(TimecodeRate, String)] = [
        (.fps24, "24"), (.fps25, "25"), (.fps2997Drop, "29.97df"), (.fps30, "30"),
    ]
    public init?(field: Value) {
        guard let match = Self.names.first(where: { .string($0.1) == field }) else { return nil }
        self = match.0
    }
    public var field: Value { .string(Self.names.first { $0.0 == self }!.1) }
}
