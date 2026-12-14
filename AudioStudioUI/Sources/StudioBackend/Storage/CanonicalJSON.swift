import CryptoKit
import Foundation

public enum CanonicalJSONError: Error, LocalizedError {
    case nonFiniteNumber
    case invalidUTF8
    case unsupportedValue

    public var errorDescription: String? {
        switch self {
        case .nonFiniteNumber: "Non-finite number in canonical JSON"
        case .invalidUTF8: "Invalid UTF-8 in canonical JSON"
        case .unsupportedValue: "Unsupported value in canonical JSON"
        }
    }
}

public enum CanonicalValue: Sendable, Equatable {
    case null
    case bool(Bool)
    case int(Int64)
    case double(Double)
    case string(String)
    case array([CanonicalValue])
    case object([String: CanonicalValue])

    public init(any value: Any) throws {
        switch value {
        case is NSNull:
            self = .null
        case let n as NSNumber:
            if CFGetTypeID(n) == CFBooleanGetTypeID() {
                self = .bool(n.boolValue)
            } else {
                let d = n.doubleValue
                guard d.isFinite else { throw CanonicalJSONError.nonFiniteNumber }
                if CFNumberIsFloatType(n) {
                    if d == 0 {
                        self = .int(0)
                    } else if d.rounded(.towardZero) == d, d >= Double(Int64.min), d < Double(Int64.max) {
                        self = .int(Int64(d))
                    } else {
                        self = .double(d)
                    }
                } else {
                    guard let integer = Int64(n.stringValue) else { throw CanonicalJSONError.unsupportedValue }
                    self = .int(integer)
                }
            }
        case let i as Int:
            self = .int(Int64(i))
        case let i as Int64:
            self = .int(i)
        case let d as Double:
            guard d.isFinite else { throw CanonicalJSONError.nonFiniteNumber }
            if d == 0 {
                self = .int(0)
            } else if d.rounded(.towardZero) == d, d >= Double(Int64.min), d < Double(Int64.max) {
                self = .int(Int64(d))
            } else {
                self = .double(d)
            }
        case let s as String:
            self = .string(s.precomposedStringWithCanonicalMapping)
        case let arr as [Any]:
            self = .array(try arr.map { try CanonicalValue(any: $0) })
        case let dict as [String: Any]:
            var out: [String: CanonicalValue] = [:]
            out.reserveCapacity(dict.count)
            for (k, v) in dict {
                out[k.precomposedStringWithCanonicalMapping] = try CanonicalValue(any: v)
            }
            self = .object(out)
        default:
            throw CanonicalJSONError.unsupportedValue
        }
    }

    public func encode() throws -> String {
        switch self {
        case .null:
            return "null"
        case .bool(let b):
            return b ? "true" : "false"
        case .int(let i):
            return String(i)
        case .double(let d):
            guard d.isFinite else { throw CanonicalJSONError.nonFiniteNumber }
            if d == 0 { return "0" }
            if d.rounded(.towardZero) == d {
                if d >= Double(Int64.min), d < Double(Int64.max) { return String(Int64(d)) }
                return String(format: "%.0f", d)
            }
            return String(d)
        case .string(let s):
            return Self.escapeString(s.precomposedStringWithCanonicalMapping)
        case .array(let arr):
            return "[" + (try arr.map { try $0.encode() }.joined(separator: ",")) + "]"
        case .object(let dict):
            let sortedKeys = dict.keys.sorted { $0.utf8.lexicographicallyPrecedes($1.utf8) }
            let parts = try sortedKeys.map { key -> String in
                let val = dict[key]!
                return Self.escapeString(key) + ":" + (try val.encode())
            }
            return "{" + parts.joined(separator: ",") + "}"
        }
    }

    private static func escapeString(_ s: String) -> String {
        var out = "\""
        out.reserveCapacity(s.count + 2)
        for scalar in s.unicodeScalars {
            switch scalar.value {
            case 0x22: out += "\\\""
            case 0x5C: out += "\\\\"
            case 0x08: out += "\\b"
            case 0x0C: out += "\\f"
            case 0x0A: out += "\\n"
            case 0x0D: out += "\\r"
            case 0x09: out += "\\t"
            case 0x00..<0x20:
                out += String(format: "\\u%04x", scalar.value)
            default:
                out.unicodeScalars.append(scalar)
            }
        }
        out += "\""
        return out
    }
}

public enum CanonicalJSON {
    public static func serialize(_ value: Any) throws -> String {
        try CanonicalValue(any: value).encode()
    }

    public static func serializeEncodable<T: Encodable>(_ value: T) throws -> String {
        let data = try JSONEncoder().encode(value)
        let obj = try JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
        return try serialize(obj)
    }

    public static func sha256Hex(of value: Any) throws -> String {
        let str = try serialize(value)
        guard let data = str.data(using: .utf8) else { throw CanonicalJSONError.invalidUTF8 }
        return sha256Hex(data: data)
    }

    public static func sha256Hex(data: Data) -> String {
        let digest = SHA256.hash(data: data)
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    public static func sha256Hex(fileAt url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while autoreleasepool(invoking: {
            let chunk = handle.readData(ofLength: 1_048_576)
            if chunk.isEmpty { return false }
            hasher.update(data: chunk)
            return true
        }) {}
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
