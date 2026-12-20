import Foundation

/// Generieke IMAP-syntaxboom: atom, string (quoted of literal), NIL of lijst.
public indirect enum IMAPValue: Equatable, Sendable {
    case atom(String)
    case string([UInt8])
    case nil_
    case list([IMAPValue])

    public var asString: String? {
        switch self {
        case .atom(let a): return a
        case .string(let b): return String(decoding: b, as: UTF8.self)
        default: return nil
        }
    }

    public var asBytes: [UInt8]? {
        switch self {
        case .string(let b): return b
        case .atom(let a): return Array(a.utf8)
        default: return nil
        }
    }

    public var asList: [IMAPValue]? {
        if case .list(let l) = self { return l }
        return nil
    }

    public var asInt: Int? {
        if case .atom(let a) = self { return Int(a) }
        return nil
    }

    public var isNil: Bool {
        if case .nil_ = self { return true }
        return false
    }
}

public enum IMAPParseError: Error, Equatable, Sendable {
    case unexpectedEnd
    case unexpected(Character, at: Int)
    case badLiteral
}

/// Parset een volledige IMAP-responsregel waarin literals al zijn ingebed als
/// `{n}\r\n` gevolgd door precies n bytes (zoals IMAPConnection ze aanlevert).
public struct IMAPTokenizer {
    let bytes: [UInt8]
    public private(set) var pos: Int

    public init(_ bytes: [UInt8], pos: Int = 0) {
        self.bytes = bytes
        self.pos = pos
    }

    public var atEnd: Bool { pos >= bytes.count }

    public mutating func skipSpaces() {
        while pos < bytes.count && bytes[pos] == 0x20 { pos += 1 }
    }

    /// Rest van de regel als tekst (voor statusteksten).
    public mutating func rest() -> String {
        skipSpaces()
        let s = String(decoding: bytes[min(pos, bytes.count)...], as: UTF8.self)
        pos = bytes.count
        return s
    }

    public mutating func peek() -> UInt8? {
        pos < bytes.count ? bytes[pos] : nil
    }

    /// Leest alle waarden tot het einde van de invoer.
    public mutating func readAll() throws -> [IMAPValue] {
        var out: [IMAPValue] = []
        skipSpaces()
        while !atEnd {
            out.append(try readValue())
            skipSpaces()
        }
        return out
    }

    public mutating func readValue() throws -> IMAPValue {
        skipSpaces()
        guard let c = peek() else { throw IMAPParseError.unexpectedEnd }
        switch c {
        case UInt8(ascii: "("):
            pos += 1
            var items: [IMAPValue] = []
            while true {
                skipSpaces()
                guard let n = peek() else { throw IMAPParseError.unexpectedEnd }
                if n == UInt8(ascii: ")") { pos += 1; break }
                items.append(try readValue())
            }
            return .list(items)
        case UInt8(ascii: "\""):
            return .string(try readQuoted())
        case UInt8(ascii: "{"):
            return .string(try readLiteral())
        default:
            let a = readAtom()
            if a.isEmpty {
                throw IMAPParseError.unexpected(Character(UnicodeScalar(c)), at: pos)
            }
            if a.uppercased() == "NIL" { return .nil_ }
            return .atom(a)
        }
    }

    mutating func readQuoted() throws -> [UInt8] {
        pos += 1 // openings-"
        var out: [UInt8] = []
        while pos < bytes.count {
            let c = bytes[pos]
            if c == UInt8(ascii: "\\") && pos + 1 < bytes.count {
                out.append(bytes[pos + 1])
                pos += 2
                continue
            }
            if c == UInt8(ascii: "\"") {
                pos += 1
                return out
            }
            out.append(c)
            pos += 1
        }
        throw IMAPParseError.unexpectedEnd
    }

    mutating func readLiteral() throws -> [UInt8] {
        pos += 1 // {
        var n = 0
        var digits = 0
        while pos < bytes.count, bytes[pos] >= 0x30, bytes[pos] <= 0x39 {
            n = n * 10 + Int(bytes[pos] - 0x30)
            pos += 1
            digits += 1
        }
        if pos < bytes.count && bytes[pos] == UInt8(ascii: "+") { pos += 1 }
        guard digits > 0, pos < bytes.count, bytes[pos] == UInt8(ascii: "}") else { throw IMAPParseError.badLiteral }
        pos += 1
        if pos < bytes.count && bytes[pos] == 0x0D { pos += 1 }
        if pos < bytes.count && bytes[pos] == 0x0A { pos += 1 }
        guard pos + n <= bytes.count else { throw IMAPParseError.badLiteral }
        let out = Array(bytes[pos..<(pos + n)])
        pos += n
        return out
    }

    /// Atom, inclusief sectie-specificaties als `BODY[HEADER.FIELDS (A B)]<0.100>`
    /// en vlaggen als `\Seen`.
    mutating func readAtom() -> String {
        let startPos = pos
        var depth = 0
        while pos < bytes.count {
            let c = bytes[pos]
            if c == UInt8(ascii: "[") { depth += 1 }
            else if c == UInt8(ascii: "]") {
                if depth == 0 { break }
                depth -= 1
            } else if depth == 0 {
                if c == 0x20 || c == UInt8(ascii: "(") || c == UInt8(ascii: ")") || c == UInt8(ascii: "\"") || c == 0x0D || c == 0x0A {
                    break
                }
                if c == UInt8(ascii: "{") && pos > startPos { break }
            }
            pos += 1
        }
        return String(decoding: bytes[startPos..<pos], as: UTF8.self)
    }
}

/// IMAP-strings veilig citeren voor commando's.
public enum IMAPQuote {
    /// true als de tekst als quoted string mag (alleen 7-bit, geen CR/LF).
    public static func canQuote(_ s: String) -> Bool {
        s.utf8.allSatisfy { $0 >= 0x20 && $0 < 0x7F }
    }

    public static func quote(_ s: String) -> String {
        var out = "\""
        for ch in s {
            if ch == "\\" || ch == "\"" { out.append("\\") }
            out.append(ch)
        }
        out.append("\"")
        return out
    }
}
