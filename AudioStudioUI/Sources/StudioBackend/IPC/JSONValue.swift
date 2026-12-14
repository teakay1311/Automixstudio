import Foundation

/// JSON values retain booleans, numbers and nested payloads at the IPC boundary.
public indirect enum JSONValue: Codable, Sendable, Equatable {
    case null, bool(Bool), integer(Int64), number(Double), string(String)
    case array([JSONValue]), object([String: JSONValue])

    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let x = try? c.decode(Bool.self) { self = .bool(x) }
        else if let x = try? c.decode(Int64.self) { self = .integer(x) }
        else if let x = try? c.decode(Double.self) { self = .number(x) }
        else if let x = try? c.decode(String.self) { self = .string(x) }
        else if let x = try? c.decode([JSONValue].self) { self = .array(x) }
        else { self = .object(try c.decode([String: JSONValue].self)) }
    }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .null: try c.encodeNil()
        case .bool(let x): try c.encode(x)
        case .integer(let x): try c.encode(x)
        case .number(let x): try c.encode(x)
        case .string(let x): try c.encode(x)
        case .array(let x): try c.encode(x)
        case .object(let x): try c.encode(x)
        }
    }
    public static func == (a: JSONValue, b: JSONValue) -> Bool {
        switch (a, b) {
        case (.null, .null): true
        case (.bool(let x), .bool(let y)): x == y
        case (.integer(let x), .integer(let y)): x == y
        case (.number(let x), .number(let y)): x == y
        case (.integer(let x), .number(let y)), (.number(let y), .integer(let x)): Int64(exactly: y) == x
        case (.string(let x), .string(let y)): x == y
        case (.array(let x), .array(let y)): x == y
        case (.object(let x), .object(let y)): x == y
        default: false
        }
    }
    public var object: [String: JSONValue]? { if case .object(let x) = self { x } else { nil } }
    public var array: [JSONValue]? { if case .array(let x) = self { x } else { nil } }
    public var string: String? { if case .string(let x) = self { x } else { nil } }
    public var bool: Bool? { if case .bool(let x) = self { x } else { nil } }
    public var integer: Int64? { if case .integer(let x) = self { x } else { nil } }
    public var number: Double? {
        switch self { case .integer(let x): Double(x); case .number(let x): x; default: nil }
    }
    public subscript(_ key: String) -> JSONValue? { object?[key] }
    public var foundation: Any {
        switch self {
        case .null: NSNull()
        case .bool(let x): x
        case .integer(let x): x
        case .number(let x): x
        case .string(let x): x
        case .array(let x): x.map(\.foundation)
        case .object(let x): x.mapValues(\.foundation)
        }
    }
    public static func decode(_ data: Data) throws -> JSONValue { try JSONDecoder().decode(JSONValue.self, from: data) }
    public var legacyString: String {
        switch self {
        case .string(let x): x
        case .bool(let x): x ? "true" : "false"
        case .integer(let x): String(x)
        case .number(let x): String(x)
        default: String(decoding: (try? JSONEncoder().encode(self)) ?? Data(), as: UTF8.self)
        }
    }
}

public enum SchemaValidationError: Error {
    case mismatch(String)
    case invalidSchema(String)
}

/// Implements the assertions used by the bundled contracts, including conditional guards.
/// Schema/data stay typed; no Python worker is started to reject a malformed request.
public struct JSONSchemaValidator: Sendable {
    public let root: JSONValue
    public init(root: JSONValue) { self.root = root }
    private func matches(_ value: JSONValue, _ schema: JSONValue, _ path: String, _ depth: Int) throws -> Bool {
        do { try check(value, schema, path, depth); return true }
        catch SchemaValidationError.mismatch { return false }
    }
    public func validate(_ value: JSONValue, schema: JSONValue? = nil) throws { try check(value, schema ?? root, "$", 0) }
    private func check(_ value: JSONValue, _ schema: JSONValue, _ path: String, _ depth: Int) throws {
        guard depth < 128 else { throw SchemaValidationError.mismatch(path + ":depth") }
        if case .bool(let accepted) = schema {
            if !accepted { throw SchemaValidationError.mismatch(path) }
            return
        }
        guard let s = schema.object else { throw SchemaValidationError.invalidSchema(path) }
        func require(_ condition: Bool, _ constraint: String) throws {
            if !condition { throw SchemaValidationError.mismatch(path + ":" + constraint) }
        }
        if let reference = s["$ref"]?.string {
            guard reference.hasPrefix("#/") else { throw SchemaValidationError.invalidSchema("external reference") }
            var target: JSONValue? = root
            for component in reference.dropFirst(2).split(separator: "/", omittingEmptySubsequences: false) {
                let key = component.replacingOccurrences(of: "~1", with: "/").replacingOccurrences(of: "~0", with: "~")
                target = target?[key]
            }
            guard let target else { throw SchemaValidationError.invalidSchema(reference) }
            try check(value, target, path, depth + 1)
        }
        if let branches = s["allOf"]?.array { for branch in branches { try check(value, branch, path, depth + 1) } }
        for keyword in ["anyOf", "oneOf"] {
            if let branches = s[keyword]?.array {
                var count = 0
                for branch in branches { if try matches(value, branch, path, depth + 1) { count += 1 } }
                try require(keyword == "oneOf" ? count == 1 : count > 0, keyword)
            }
        }
        if let excluded = s["not"] { try require(!(try matches(value, excluded, path, depth + 1)), "not") }
        if let condition = s["if"] {
            let branch = try matches(value, condition, path, depth + 1) ? s["then"] : s["else"]
            if let branch { try check(value, branch, path, depth + 1) }
        }
        if let constant = s["const"] { try require(value == constant, "const") }
        if let options = s["enum"]?.array { try require(options.contains(value), "enum") }
        if let type = s["type"] {
            let names = type.array?.compactMap(\.string) ?? [type.string].compactMap { $0 }
            guard !names.isEmpty else { throw SchemaValidationError.invalidSchema(path + ":type") }
            let accepts = names.contains { name in
                switch (name, value) {
                case ("null", .null), ("boolean", .bool), ("string", .string), ("array", .array), ("object", .object), ("integer", .integer), ("number", .integer), ("number", .number): true
                case ("integer", .number(let n)): n.isFinite && n.rounded() == n && abs(n) <= 9_007_199_254_740_992
                default: false
                }
            }
            try require(accepts, "type")
        }
        if let number = value.number {
            try require(number.isFinite, "finite")
            if let minimum = s["minimum"]?.number { try require(number >= minimum, "minimum") }
            if let maximum = s["maximum"]?.number { try require(number <= maximum, "maximum") }
            if let minimum = s["exclusiveMinimum"]?.number { try require(number > minimum, "exclusiveMinimum") }
            if let maximum = s["exclusiveMaximum"]?.number { try require(number < maximum, "exclusiveMaximum") }
        }
        if let string = value.string {
            if let count = s["minLength"]?.number { try require(Double(string.unicodeScalars.count) >= count, "minLength") }
            if let count = s["maxLength"]?.number { try require(Double(string.unicodeScalars.count) <= count, "maxLength") }
            if let pattern = s["pattern"]?.string {
                let regex = try NSRegularExpression(pattern: pattern)
                try require(regex.firstMatch(in: string, range: NSRange(string.startIndex..., in: string)) != nil, "pattern")
            }
        }
        if let array = value.array {
            if let count = s["minItems"]?.number { try require(Double(array.count) >= count, "minItems") }
            if let count = s["maxItems"]?.number { try require(Double(array.count) <= count, "maxItems") }
            if s["uniqueItems"]?.bool == true {
                for i in array.indices { try require(!array[..<i].contains(array[i]), "uniqueItems") }
            }
            if let items = s["items"] { for (i, item) in array.enumerated() { try check(item, items, path + "[\(i)]", depth + 1) } }
        }
        if let object = value.object {
            if let count = s["minProperties"]?.number { try require(Double(object.count) >= count, "minProperties") }
            if let count = s["maxProperties"]?.number { try require(Double(object.count) <= count, "maxProperties") }
            for key in s["required"]?.array?.compactMap(\.string) ?? [] { try require(object[key] != nil, "required." + key) }
            let properties = s["properties"]?.object ?? [:]
            for (key, item) in object {
                if let names = s["propertyNames"] { try check(.string(key), names, path, depth + 1) }
                if let property = properties[key] { try check(item, property, path + "." + key, depth + 1) }
                else if let additional = s["additionalProperties"] { try check(item, additional, path + "." + key, depth + 1) }
            }
        }
    }
}
