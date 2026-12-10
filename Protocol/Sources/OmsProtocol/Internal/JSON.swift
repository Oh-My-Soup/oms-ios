import Foundation

/// A JSON value that keeps object key order (kotlinx `JsonElement` semantics).
///
/// Numbers keep their literal text, as kotlinx `JsonLiteral` does: `3` and `3.0` are different
/// values, and re-encoding prints the literal unchanged. Object equality ignores key order
/// (kotlinx `JsonObject` is a `Map`).
enum JSONValue: Equatable {
    case null
    case bool(Bool)
    /// The number's literal text, e.g. `3`, `-1.5e3`.
    case number(String)
    case string(String)
    case array([JSONValue])
    case object(JSONObject)

    static func int(_ value: Int64) -> JSONValue { .number(String(value)) }

    static func int(_ value: Int) -> JSONValue { .number(String(value)) }

    var asObject: JSONObject? {
        if case .object(let object) = self { return object }
        return nil
    }

    var asArray: [JSONValue]? {
        if case .array(let array) = self { return array }
        return nil
    }

    /// The string of a string primitive (kotlinx `isString`), else nil.
    var stringValue: String? {
        if case .string(let text) = self { return text }
        return nil
    }

    /// True for every primitive (kotlinx `JsonPrimitive`, which includes `JsonNull`).
    var isPrimitive: Bool {
        switch self {
        case .null, .bool, .number, .string: return true
        case .array, .object: return false
        }
    }

    /// kotlinx `JsonPrimitive.content` for a non-string primitive.
    fileprivate var literalContent: String? {
        switch self {
        case .null: return "null"
        case .bool(let value): return value ? "true" : "false"
        case .number(let text): return text
        default: return nil
        }
    }
}

/// An insertion-ordered JSON object. Setting an existing key keeps its position (LinkedHashMap).
struct JSONObject: Equatable {
    private(set) var keys: [String] = []
    private var storage: [String: JSONValue] = [:]

    init() {}

    init(_ pairs: [(String, JSONValue)]) {
        for (key, value) in pairs { self[key] = value }
    }

    var count: Int { keys.count }

    var isEmpty: Bool { keys.isEmpty }

    var values: [JSONValue] { keys.map { storage[$0]! } }

    var pairs: [(key: String, value: JSONValue)] { keys.map { ($0, storage[$0]!) } }

    subscript(key: String) -> JSONValue? {
        get { storage[key] }
        set {
            if let newValue {
                if storage.updateValue(newValue, forKey: key) == nil { keys.append(key) }
            } else if storage.removeValue(forKey: key) != nil {
                keys.removeAll { $0 == key }
            }
        }
    }

    func contains(_ key: String) -> Bool { storage[key] != nil }

    /// kotlinx `map - key`.
    func removing(_ key: String) -> JSONObject {
        var copy = self
        copy[key] = nil
        return copy
    }

    /// kotlinx `map + other`: existing keys keep their position, new ones are appended.
    func merging(_ other: JSONObject) -> JSONObject {
        var copy = self
        for (key, value) in other.pairs { copy[key] = value }
        return copy
    }

    func setting(_ key: String, _ value: JSONValue) -> JSONObject {
        var copy = self
        copy[key] = value
        return copy
    }

    static func == (lhs: JSONObject, rhs: JSONObject) -> Bool { lhs.storage == rhs.storage }

    // MARK: JsonUtil helpers

    func obj(_ key: String) -> JSONObject? { self[key]?.asObject }

    func arr(_ key: String) -> [JSONValue]? { self[key]?.asArray }

    func str(_ key: String) -> String? { self[key]?.stringValue }

    func bool(_ key: String) -> Bool? {
        switch self[key] {
        case .bool(let value)?: return value
        default: return nil
        }
    }

    func double(_ key: String) -> Double? {
        guard let content = self[key]?.literalContent else { return nil }
        return JSONNumbers.double(content)
    }

    /// An integral JSON number (JS numbers may arrive as `3.0`).
    func long(_ key: String) -> Int64? {
        guard let content = self[key]?.literalContent else { return nil }
        return JSONNumbers.long(content)
    }

    /// `long` within the 32-bit range (Kotlin `Int`).
    func int(_ key: String) -> Int? {
        guard let value = long(key), value >= Int64(Int32.min), value <= Int64(Int32.max) else { return nil }
        return Int(value)
    }
}

enum JSONNumbers {
    /// Kotlin `String.toDoubleOrNull` for JSON number literals.
    static func double(_ content: String) -> Double? {
        guard content != "null", content != "true", content != "false" else { return nil }
        return Double(content)
    }

    /// `longOrNull`, then an integral double below 9e15.
    static func long(_ content: String) -> Int64? {
        if let value = Int64(content) { return value }
        guard let d = double(content) else { return nil }
        if d.isFinite && d == d.rounded(.down) && abs(d) < 9.0e15 { return Int64(d) }
        return nil
    }

    /// kotlinx `JsonPrimitive.intOrNull`: the content as a 32-bit integer, string or not.
    static func int(_ value: JSONValue) -> Int? {
        let content: String
        switch value {
        case .string(let text): content = text
        case .number(let text): content = text
        default: return nil
        }
        return Int32(content).map(Int.init)
    }
}

// MARK: - Parsing

enum JSON {
    /// Parses one JSON value, or nil when [text] is not valid JSON.
    static func parse(_ text: String) -> JSONValue? {
        var parser = JSONParser(bytes: Array(text.utf8))
        return parser.parseDocument()
    }

    static func parse(_ data: Data) -> JSONValue? {
        var parser = JSONParser(bytes: Array(data))
        return parser.parseDocument()
    }

    /// Parses one JSON object, or nil when [text] is not a JSON object.
    static func parseObject(_ text: String) -> JSONObject? { parse(text)?.asObject }

    // MARK: Encoding

    /// Compact encoding (kotlinx default `Json`).
    static func encode(_ value: JSONValue) -> String {
        var out = ""
        write(value, into: &out, indent: nil, level: 0)
        return out
    }

    static func encode(_ object: JSONObject) -> String { encode(.object(object)) }

    /// Pretty encoding with a two-space indent (kotlinx `prettyPrint`).
    static func pretty(_ value: JSONValue) -> String {
        var out = ""
        write(value, into: &out, indent: "  ", level: 0)
        return out
    }

    private static func newline(_ out: inout String, _ indent: String?, _ level: Int) {
        guard let indent else { return }
        out.append("\n")
        for _ in 0..<level { out.append(indent) }
    }

    private static func write(_ value: JSONValue, into out: inout String, indent: String?, level: Int) {
        switch value {
        case .null: out.append("null")
        case .bool(let b): out.append(b ? "true" : "false")
        case .number(let text): out.append(text)
        case .string(let text): writeString(text, into: &out)
        case .array(let items):
            out.append("[")
            if !items.isEmpty {
                for (index, item) in items.enumerated() {
                    if index > 0 { out.append(",") }
                    newline(&out, indent, level + 1)
                    write(item, into: &out, indent: indent, level: level + 1)
                }
                newline(&out, indent, level)
            }
            out.append("]")
        case .object(let object):
            out.append("{")
            if !object.isEmpty {
                for (index, pair) in object.pairs.enumerated() {
                    if index > 0 { out.append(",") }
                    newline(&out, indent, level + 1)
                    writeString(pair.key, into: &out)
                    out.append(indent == nil ? ":" : ": ")
                    write(pair.value, into: &out, indent: indent, level: level + 1)
                }
                newline(&out, indent, level)
            }
            out.append("}")
        }
    }

    private static let hex: [Character] = Array("0123456789abcdef")

    private static func writeString(_ text: String, into out: inout String) {
        out.append("\"")
        for scalar in text.unicodeScalars {
            switch scalar {
            case "\"": out.append("\\\"")
            case "\\": out.append("\\\\")
            case "\n": out.append("\\n")
            case "\r": out.append("\\r")
            case "\t": out.append("\\t")
            case "\u{08}": out.append("\\b")
            case "\u{0C}": out.append("\\f")
            default:
                if scalar.value < 0x20 {
                    out.append("\\u00")
                    out.append(hex[Int(scalar.value >> 4)])
                    out.append(hex[Int(scalar.value & 0xF)])
                } else {
                    out.unicodeScalars.append(scalar)
                }
            }
        }
        out.append("\"")
    }
}

/// A small strict RFC 8259 parser over UTF-8 bytes. Duplicate keys: the last value wins.
private struct JSONParser {
    let bytes: [UInt8]
    var pos = 0
    var depth = 0

    init(bytes: [UInt8]) { self.bytes = bytes }

    mutating func parseDocument() -> JSONValue? {
        skipWhitespace()
        guard let value = parseValue() else { return nil }
        skipWhitespace()
        return pos == bytes.count ? value : nil
    }

    private mutating func skipWhitespace() {
        while pos < bytes.count {
            switch bytes[pos] {
            case 0x20, 0x09, 0x0A, 0x0D: pos += 1
            default: return
            }
        }
    }

    private mutating func parseValue() -> JSONValue? {
        guard pos < bytes.count else { return nil }
        switch bytes[pos] {
        case UInt8(ascii: "{"): return parseObject()
        case UInt8(ascii: "["): return parseArray()
        case UInt8(ascii: "\""): return parseString().map(JSONValue.string)
        case UInt8(ascii: "t"): return literal("true", .bool(true))
        case UInt8(ascii: "f"): return literal("false", .bool(false))
        case UInt8(ascii: "n"): return literal("null", .null)
        default: return parseNumber()
        }
    }

    private mutating func literal(_ word: String, _ value: JSONValue) -> JSONValue? {
        let utf8 = Array(word.utf8)
        guard pos + utf8.count <= bytes.count, Array(bytes[pos..<(pos + utf8.count)]) == utf8 else { return nil }
        pos += utf8.count
        return value
    }

    private mutating func parseObject() -> JSONValue? {
        depth += 1
        defer { depth -= 1 }
        guard depth < 512 else { return nil }
        pos += 1
        var object = JSONObject()
        skipWhitespace()
        if pos < bytes.count, bytes[pos] == UInt8(ascii: "}") {
            pos += 1
            return .object(object)
        }
        while true {
            skipWhitespace()
            guard pos < bytes.count, bytes[pos] == UInt8(ascii: "\""), let key = parseString() else { return nil }
            skipWhitespace()
            guard pos < bytes.count, bytes[pos] == UInt8(ascii: ":") else { return nil }
            pos += 1
            skipWhitespace()
            guard let value = parseValue() else { return nil }
            object[key] = value
            skipWhitespace()
            guard pos < bytes.count else { return nil }
            if bytes[pos] == UInt8(ascii: ",") {
                pos += 1
                continue
            }
            if bytes[pos] == UInt8(ascii: "}") {
                pos += 1
                return .object(object)
            }
            return nil
        }
    }

    private mutating func parseArray() -> JSONValue? {
        depth += 1
        defer { depth -= 1 }
        guard depth < 512 else { return nil }
        pos += 1
        var items: [JSONValue] = []
        skipWhitespace()
        if pos < bytes.count, bytes[pos] == UInt8(ascii: "]") {
            pos += 1
            return .array(items)
        }
        while true {
            skipWhitespace()
            guard let value = parseValue() else { return nil }
            items.append(value)
            skipWhitespace()
            guard pos < bytes.count else { return nil }
            if bytes[pos] == UInt8(ascii: ",") {
                pos += 1
                continue
            }
            if bytes[pos] == UInt8(ascii: "]") {
                pos += 1
                return .array(items)
            }
            return nil
        }
    }

    private mutating func parseNumber() -> JSONValue? {
        let start = pos
        if pos < bytes.count, bytes[pos] == UInt8(ascii: "-") { pos += 1 }
        guard pos < bytes.count, isDigit(bytes[pos]) else { return nil }
        if bytes[pos] == UInt8(ascii: "0") {
            pos += 1
        } else {
            while pos < bytes.count, isDigit(bytes[pos]) { pos += 1 }
        }
        if pos < bytes.count, bytes[pos] == UInt8(ascii: ".") {
            pos += 1
            guard pos < bytes.count, isDigit(bytes[pos]) else { return nil }
            while pos < bytes.count, isDigit(bytes[pos]) { pos += 1 }
        }
        if pos < bytes.count, bytes[pos] == UInt8(ascii: "e") || bytes[pos] == UInt8(ascii: "E") {
            pos += 1
            if pos < bytes.count, bytes[pos] == UInt8(ascii: "+") || bytes[pos] == UInt8(ascii: "-") { pos += 1 }
            guard pos < bytes.count, isDigit(bytes[pos]) else { return nil }
            while pos < bytes.count, isDigit(bytes[pos]) { pos += 1 }
        }
        return .number(String(decoding: bytes[start..<pos], as: UTF8.self))
    }

    private func isDigit(_ byte: UInt8) -> Bool { byte >= 0x30 && byte <= 0x39 }

    private mutating func parseString() -> String? {
        pos += 1
        var buffer: [UInt8] = []
        var runStart = pos
        while pos < bytes.count {
            let byte = bytes[pos]
            if byte == UInt8(ascii: "\"") {
                buffer.append(contentsOf: bytes[runStart..<pos])
                pos += 1
                return String(decoding: buffer, as: UTF8.self)
            }
            if byte < 0x20 { return nil }
            if byte != UInt8(ascii: "\\") {
                pos += 1
                continue
            }
            buffer.append(contentsOf: bytes[runStart..<pos])
            pos += 1
            guard pos < bytes.count else { return nil }
            let escape = bytes[pos]
            pos += 1
            switch escape {
            case UInt8(ascii: "\""): buffer.append(0x22)
            case UInt8(ascii: "\\"): buffer.append(0x5C)
            case UInt8(ascii: "/"): buffer.append(0x2F)
            case UInt8(ascii: "b"): buffer.append(0x08)
            case UInt8(ascii: "f"): buffer.append(0x0C)
            case UInt8(ascii: "n"): buffer.append(0x0A)
            case UInt8(ascii: "r"): buffer.append(0x0D)
            case UInt8(ascii: "t"): buffer.append(0x09)
            case UInt8(ascii: "u"):
                guard var unit = hex4() else { return nil }
                var scalar: Unicode.Scalar?
                if unit >= 0xD800 && unit < 0xDC00 {
                    // High surrogate: pair it with a following \uDC00-\uDFFF escape.
                    if pos + 1 < bytes.count, bytes[pos] == UInt8(ascii: "\\"), bytes[pos + 1] == UInt8(ascii: "u") {
                        let save = pos
                        pos += 2
                        if let low = hex4(), low >= 0xDC00 && low < 0xE000 {
                            unit = 0x10000 + ((unit - 0xD800) << 10) + (low - 0xDC00)
                            scalar = Unicode.Scalar(unit)
                        } else {
                            pos = save
                        }
                    }
                } else {
                    scalar = Unicode.Scalar(unit)
                }
                // Lone surrogates cannot live in a Swift String: U+FFFD, as a lenient decoder would.
                buffer.append(contentsOf: Array(String(scalar ?? "\u{FFFD}").utf8))
            default:
                return nil
            }
            runStart = pos
        }
        return nil
    }

    private mutating func hex4() -> UInt32? {
        guard pos + 4 <= bytes.count else { return nil }
        var value: UInt32 = 0
        for _ in 0..<4 {
            let byte = bytes[pos]
            let digit: UInt32
            switch byte {
            case 0x30...0x39: digit = UInt32(byte - 0x30)
            case 0x41...0x46: digit = UInt32(byte - 0x41 + 10)
            case 0x61...0x66: digit = UInt32(byte - 0x61 + 10)
            default: return nil
            }
            value = value << 4 | digit
            pos += 1
        }
        return value
    }
}

// MARK: - Kotlin string helpers

extension String {
    /// Kotlin `trim()`: strips leading and trailing whitespace.
    var ktTrimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }

    /// Kotlin `isNotBlank()`.
    var isNotBlank: Bool { !ktTrimmed.isEmpty }

    /// Kotlin `String.length` (UTF-16 code units).
    var utf16Length: Int { utf16.count }

    /// Kotlin `take(n)`: the first [n] UTF-16 code units (a split surrogate pair is dropped whole).
    func takeUtf16(_ n: Int) -> String {
        if utf16.count <= n { return self }
        var end = utf16.index(utf16.startIndex, offsetBy: n)
        // Never split a surrogate pair.
        if let scalarEnd = end.samePosition(in: unicodeScalars) {
            end = scalarEnd
        } else {
            end = utf16.index(before: end)
        }
        return String(unicodeScalars[..<end])
    }

    /// Kotlin `lineSequence()`: splits on `\r\n`, `\n` and `\r`.
    var ktLines: [String] {
        var lines: [String] = []
        var current = String.UnicodeScalarView()
        var iterator = unicodeScalars.makeIterator()
        var pendingCR = false
        while let scalar = iterator.next() {
            if pendingCR {
                pendingCR = false
                if scalar == "\n" { continue }
            }
            if scalar == "\n" || scalar == "\r" {
                lines.append(String(current))
                current = String.UnicodeScalarView()
                pendingCR = scalar == "\r"
            } else {
                current.append(scalar)
            }
        }
        lines.append(String(current))
        return lines
    }
}
