import Foundation

/// A JSON value. MCP messages are JSON-RPC 2.0, so the whole protocol layer is built on this one type.
public enum JSONValue: Sendable, Hashable, Codable {
    case null
    case bool(Bool)
    case int(Int)
    case double(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])

    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let value = try? container.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? container.decode(Int.self) {
            self = .int(value)
        } else if let value = try? container.decode(Double.self) {
            self = .double(value)
        } else if let value = try? container.decode(String.self) {
            self = .string(value)
        } else if let value = try? container.decode([JSONValue].self) {
            self = .array(value)
        } else {
            self = .object(try container.decode([String: JSONValue].self))
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null: try container.encodeNil()
        case .bool(let value): try container.encode(value)
        case .int(let value): try container.encode(value)
        case .double(let value): try container.encode(value)
        case .string(let value): try container.encode(value)
        case .array(let value): try container.encode(value)
        case .object(let value): try container.encode(value)
        }
    }

    public var stringValue: String? {
        if case .string(let value) = self { value } else { nil }
    }

    public var intValue: Int? {
        switch self {
        case .int(let value): value
        case .double(let value): value == value.rounded() && abs(value) < 9e15 ? Int(value) : nil
        default: nil
        }
    }

    public var boolValue: Bool? {
        if case .bool(let value) = self { value } else { nil }
    }

    public var arrayValue: [JSONValue]? {
        if case .array(let value) = self { value } else { nil }
    }

    public var objectValue: [String: JSONValue]? {
        if case .object(let value) = self { value } else { nil }
    }

    public subscript(key: String) -> JSONValue? {
        objectValue?[key]
    }

    /// Compact JSON on a single line (no raw line breaks: control characters are escaped), keys sorted so the
    /// output is deterministic.
    public func serialized() -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return (try? encoder.encode(self)) ?? Data("null".utf8)
    }

    /// Indented JSON with sorted keys, for text a person reads or pastes (a configuration file).
    public func prettyPrinted() -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes, .prettyPrinted]
        return (try? encoder.encode(self)).flatMap { String(bytes: $0, encoding: .utf8) } ?? "null"
    }

    public func serializedString() -> String {
        String(bytes: serialized(), encoding: .utf8) ?? "null"
    }

    /// Parses a JSON document, `nil` for anything that is not valid JSON.
    ///
    /// A number outside the range of `Double` (`1e400`) is valid JSON; it is read as the largest finite value of
    /// that sign, so the message still parses and a tool rejects the argument by its own range check.
    public static func parse(_ data: Data) -> JSONValue? {
        let decoder = JSONDecoder()
        if let value = try? decoder.decode(JSONValue.self, from: data) { return value }
        guard let clamped = clampingHugeNumbers(data) else { return nil }
        return try? decoder.decode(JSONValue.self, from: clamped)
    }

    /// The input with every number token that overflows `Double` replaced; nil when there is none.
    private static func clampingHugeNumbers(_ data: Data) -> Data? {
        var output = Data()
        output.reserveCapacity(data.count)
        var changed = false
        var inString = false
        var escaped = false
        let bytes = Array(data)
        var index = 0
        func isNumberByte(_ byte: UInt8) -> Bool {
            (0x30...0x39).contains(byte) || byte == 0x2B || byte == 0x2D || byte == 0x2E || byte == 0x65 || byte == 0x45
        }
        while index < bytes.count {
            let byte = bytes[index]
            if inString {
                if escaped {
                    escaped = false
                } else if byte == 0x5C {
                    escaped = true
                } else if byte == 0x22 {
                    inString = false
                }
                output.append(byte)
                index += 1
            } else if byte == 0x22 {
                inString = true
                output.append(byte)
                index += 1
            } else if isNumberByte(byte) {
                var end = index
                while end < bytes.count, isNumberByte(bytes[end]) { end += 1 }
                let token = String(bytes: bytes[index..<end], encoding: .utf8) ?? ""
                if let number = Double(token), number.isInfinite {
                    output.append(
                        contentsOf: Array((number < 0 ? "-1.7976931348623157e308" : "1.7976931348623157e308").utf8))
                    changed = true
                } else {
                    output.append(contentsOf: bytes[index..<end])
                }
                index = end
            } else {
                output.append(byte)
                index += 1
            }
        }
        return changed ? output : nil
    }
}

extension JSONValue: ExpressibleByNilLiteral {
    public init(nilLiteral: ()) { self = .null }
}

extension JSONValue: ExpressibleByBooleanLiteral {
    public init(booleanLiteral value: Bool) { self = .bool(value) }
}

extension JSONValue: ExpressibleByIntegerLiteral {
    public init(integerLiteral value: Int) { self = .int(value) }
}

extension JSONValue: ExpressibleByFloatLiteral {
    public init(floatLiteral value: Double) { self = .double(value) }
}

extension JSONValue: ExpressibleByStringInterpolation {
    public init(stringLiteral value: String) { self = .string(value) }
}

extension JSONValue: ExpressibleByArrayLiteral {
    public init(arrayLiteral elements: JSONValue...) { self = .array(elements) }
}

extension JSONValue: ExpressibleByDictionaryLiteral {
    public init(dictionaryLiteral elements: (String, JSONValue)...) {
        self = .object(Dictionary(elements, uniquingKeysWith: { _, last in last }))
    }
}
