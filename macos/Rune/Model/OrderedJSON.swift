import Foundation

/// A tiny order-preserving JSON model, used only for editing the user's
/// `~/.claude/settings.json`. Foundation's JSONSerialization loses key order,
/// which would turn rune's small, reversible edit into a noisy rewrite of the
/// whole file. Numbers keep their original text so they round-trip exactly.
indirect enum JSONValue: Equatable {
    case object([(String, JSONValue)])
    case array([JSONValue])
    case string(String)
    case number(String)
    case bool(Bool)
    case null

    static func == (a: JSONValue, b: JSONValue) -> Bool {
        switch (a, b) {
        case let (.object(x), .object(y)):
            return x.count == y.count && zip(x, y).allSatisfy { $0.0 == $1.0 && $0.1 == $1.1 }
        case let (.array(x), .array(y)): return x == y
        case let (.string(x), .string(y)): return x == y
        case let (.number(x), .number(y)): return x == y
        case let (.bool(x), .bool(y)): return x == y
        case (.null, .null): return true
        default: return false
        }
    }

    subscript(key: String) -> JSONValue? {
        get {
            if case let .object(pairs) = self { return pairs.first { $0.0 == key }?.1 }
            return nil
        }
        set {
            guard case var .object(pairs) = self else { return }
            if let i = pairs.firstIndex(where: { $0.0 == key }) {
                if let v = newValue { pairs[i].1 = v } else { pairs.remove(at: i) }
            } else if let v = newValue {
                pairs.append((key, v))
            }
            self = .object(pairs)
        }
    }

    var stringValue: String? { if case let .string(s) = self { return s }; return nil }
    var arrayValue: [JSONValue]? { if case let .array(a) = self { return a }; return nil }
    var isObject: Bool { if case .object = self { return true }; return false }
    var objectPairs: [(String, JSONValue)]? { if case let .object(p) = self { return p }; return nil }

    // MARK: Parsing

    struct ParseError: Error, CustomStringConvertible {
        let message: String
        var description: String { message }
    }

    static func parse(_ text: String) throws -> JSONValue {
        var p = Parser(scalars: Array(text.unicodeScalars))
        p.skipWS()
        let v = try p.value()
        p.skipWS()
        guard p.i == p.scalars.count else { throw ParseError(message: "trailing characters at offset \(p.i)") }
        return v
    }

    private struct Parser {
        let scalars: [Unicode.Scalar]
        var i = 0

        mutating func skipWS() {
            while i < scalars.count, [" ", "\n", "\r", "\t"].contains(scalars[i]) { i += 1 }
        }

        mutating func expect(_ c: Unicode.Scalar) throws {
            guard i < scalars.count, scalars[i] == c else { throw ParseError(message: "expected '\(c)' at offset \(i)") }
            i += 1
        }

        mutating func value() throws -> JSONValue {
            guard i < scalars.count else { throw ParseError(message: "unexpected end of input") }
            switch scalars[i] {
            case "{": return try object()
            case "[": return try array()
            case "\"": return .string(try string())
            case "t": try literal("true"); return .bool(true)
            case "f": try literal("false"); return .bool(false)
            case "n": try literal("null"); return .null
            default: return try number()
            }
        }

        mutating func literal(_ word: String) throws {
            for c in word.unicodeScalars { try expect(c) }
        }

        mutating func object() throws -> JSONValue {
            try expect("{")
            var pairs: [(String, JSONValue)] = []
            skipWS()
            if i < scalars.count, scalars[i] == "}" { i += 1; return .object(pairs) }
            while true {
                skipWS()
                let k = try string()
                skipWS(); try expect(":"); skipWS()
                let v = try value()
                pairs.append((k, v))
                skipWS()
                guard i < scalars.count else { throw ParseError(message: "unterminated object") }
                if scalars[i] == "," { i += 1; continue }
                try expect("}")
                return .object(pairs)
            }
        }

        mutating func array() throws -> JSONValue {
            try expect("[")
            var items: [JSONValue] = []
            skipWS()
            if i < scalars.count, scalars[i] == "]" { i += 1; return .array(items) }
            while true {
                skipWS()
                items.append(try value())
                skipWS()
                guard i < scalars.count else { throw ParseError(message: "unterminated array") }
                if scalars[i] == "," { i += 1; continue }
                try expect("]")
                return .array(items)
            }
        }

        mutating func string() throws -> String {
            try expect("\"")
            var out = String.UnicodeScalarView()
            while i < scalars.count {
                let c = scalars[i]; i += 1
                if c == "\"" { return String(out) }
                if c == "\\" {
                    guard i < scalars.count else { break }
                    let e = scalars[i]; i += 1
                    switch e {
                    case "\"": out.append("\"")
                    case "\\": out.append("\\")
                    case "/": out.append("/")
                    case "b": out.append("\u{08}")
                    case "f": out.append("\u{0C}")
                    case "n": out.append("\n")
                    case "r": out.append("\r")
                    case "t": out.append("\t")
                    case "u":
                        var code = try hex4()
                        if (0xD800...0xDBFF).contains(code), i + 1 < scalars.count, scalars[i] == "\\", scalars[i + 1] == "u" {
                            i += 2
                            let low = try hex4()
                            code = 0x10000 + ((code - 0xD800) << 10) + (low - 0xDC00)
                        }
                        out.append(Unicode.Scalar(code) ?? "\u{FFFD}")
                    default: throw ParseError(message: "bad escape at offset \(i)")
                    }
                } else {
                    out.append(c)
                }
            }
            throw ParseError(message: "unterminated string")
        }

        mutating func hex4() throws -> UInt32 {
            guard i + 4 <= scalars.count else { throw ParseError(message: "bad \\u escape") }
            let s = String(String.UnicodeScalarView(scalars[i..<i + 4]))
            guard let v = UInt32(s, radix: 16) else { throw ParseError(message: "bad \\u escape") }
            i += 4
            return v
        }

        mutating func number() throws -> JSONValue {
            let start = i
            while i < scalars.count, "+-0123456789.eE".unicodeScalars.contains(scalars[i]) { i += 1 }
            guard i > start else { throw ParseError(message: "unexpected character at offset \(i)") }
            let s = String(String.UnicodeScalarView(scalars[start..<i]))
            guard Double(s) != nil else { throw ParseError(message: "bad number '\(s)'") }
            return .number(s)
        }
    }

    // MARK: Serializing (2-space pretty, the format Claude Code writes)

    func pretty() -> String {
        var out = ""
        write(into: &out, indent: 0)
        return out
    }

    private func write(into out: inout String, indent: Int) {
        let pad = String(repeating: "  ", count: indent)
        let inner = String(repeating: "  ", count: indent + 1)
        switch self {
        case let .object(pairs):
            if pairs.isEmpty { out += "{}"; return }
            out += "{\n"
            for (n, (k, v)) in pairs.enumerated() {
                out += inner + Self.quote(k) + ": "
                v.write(into: &out, indent: indent + 1)
                out += n == pairs.count - 1 ? "\n" : ",\n"
            }
            out += pad + "}"
        case let .array(items):
            if items.isEmpty { out += "[]"; return }
            out += "[\n"
            for (n, v) in items.enumerated() {
                out += inner
                v.write(into: &out, indent: indent + 1)
                out += n == items.count - 1 ? "\n" : ",\n"
            }
            out += pad + "]"
        case let .string(s): out += Self.quote(s)
        case let .number(n): out += n
        case let .bool(b): out += b ? "true" : "false"
        case .null: out += "null"
        }
    }

    static func quote(_ s: String) -> String {
        var out = "\""
        for c in s.unicodeScalars {
            switch c {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            case "\u{08}": out += "\\b"
            case "\u{0C}": out += "\\f"
            default:
                if c.value < 0x20 { out += String(format: "\\u%04x", c.value) } else { out.unicodeScalars.append(c) }
            }
        }
        return out + "\""
    }
}
