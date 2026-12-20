import Foundation

/// Coderen van headers voor uitgaande mail.
public enum HeaderEncoding {
    static let atext: Set<UInt8> = {
        var s = Set<UInt8>()
        for c in UInt8(ascii: "a")...UInt8(ascii: "z") { s.insert(c) }
        for c in UInt8(ascii: "A")...UInt8(ascii: "Z") { s.insert(c) }
        for c in UInt8(ascii: "0")...UInt8(ascii: "9") { s.insert(c) }
        for c in "!#$%&'*+-/=?^_`{|}~ ".utf8 { s.insert(c) }
        return s
    }()

    /// Naam in een adres: kaal als het mag, tussen aanhalingstekens bij leestekens,
    /// RFC 2047 bij niet-ASCII.
    public static func encodePhrase(_ s: String) -> String {
        if s.utf8.allSatisfy({ $0 < 0x80 }) {
            if s.utf8.allSatisfy({ atext.contains($0) }) { return s }
            let escaped = s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
            return "\"\(escaped)\""
        }
        return encodeWords(s)
    }

    /// Ongestructureerde tekst (Subject): ASCII blijft staan, anders RFC 2047.
    public static func encodeText(_ s: String) -> String {
        if s.utf8.allSatisfy({ $0 >= 0x20 && $0 < 0x7F }) { return s }
        return encodeWords(s)
    }

    /// Base64 encoded-words van max 75 tekens, gesplitst op tekengrenzen.
    static func encodeWords(_ s: String) -> String {
        var words: [String] = []
        var chunk: [UInt8] = []
        // 75 - "=?UTF-8?B?" (10) - "?=" (2) = 63 base64-tekens → 45 bytes per woord
        for ch in s {
            let bytes = Array(String(ch).utf8)
            if chunk.count + bytes.count > 45 {
                words.append("=?UTF-8?B?" + Data(chunk).base64EncodedString() + "?=")
                chunk = []
            }
            chunk.append(contentsOf: bytes)
        }
        if !chunk.isEmpty { words.append("=?UTF-8?B?" + Data(chunk).base64EncodedString() + "?=") }
        return words.joined(separator: "\r\n ")
    }
}

/// IMAP-mapnamen (RFC 3501 §5.1.3): UTF-16 in aangepaste base64 tussen & en -.
public enum ModifiedUTF7 {
    static let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+,".utf8)
    static let reverse: [UInt8: UInt8] = {
        var r: [UInt8: UInt8] = [:]
        for (i, c) in alphabet.enumerated() { r[c] = UInt8(i) }
        return r
    }()

    public static func decode(_ s: String) -> String {
        var out = ""
        let b = Array(s.utf8)
        var i = 0
        while i < b.count {
            if b[i] != UInt8(ascii: "&") {
                // gewone ASCII; bij onverwachte 8-bit (sommige servers sturen UTF-8) gewoon doorgeven
                let startI = i
                while i < b.count && b[i] != UInt8(ascii: "&") { i += 1 }
                out += String(decoding: b[startI..<i], as: UTF8.self)
                continue
            }
            guard let end = b[(i + 1)...].firstIndex(of: UInt8(ascii: "-")) else {
                out += String(decoding: b[i...], as: UTF8.self)
                break
            }
            if end == i + 1 {
                out += "&"
            } else {
                var bits = 0
                var acc: UInt32 = 0
                var units: [UInt16] = []
                for c in b[(i + 1)..<end] {
                    guard let v = reverse[c] else { continue }
                    acc = (acc << 6) | UInt32(v)
                    bits += 6
                    if bits >= 16 {
                        bits -= 16
                        units.append(UInt16((acc >> UInt32(bits)) & 0xFFFF))
                    }
                }
                out += String(decoding: units, as: UTF16.self)
            }
            i = end + 1
        }
        return out
    }

    public static func encode(_ s: String) -> String {
        var out = ""
        var pending: [UInt16] = []
        func flush() {
            guard !pending.isEmpty else { return }
            var bytes: [UInt8] = []
            for u in pending { bytes.append(UInt8(u >> 8)); bytes.append(UInt8(u & 0xFF)) }
            var enc = ""
            var i = 0
            while i < bytes.count {
                let b0 = UInt32(bytes[i])
                let b1 = i + 1 < bytes.count ? UInt32(bytes[i + 1]) : 0
                let b2 = i + 2 < bytes.count ? UInt32(bytes[i + 2]) : 0
                let n = (b0 << 16) | (b1 << 8) | b2
                let chars = min(4, (bytes.count - i) * 8 / 6 + ((bytes.count - i) * 8 % 6 == 0 ? 0 : 1))
                for k in 0..<chars {
                    enc.append(Character(UnicodeScalar(alphabet[Int((n >> UInt32(18 - 6 * k)) & 0x3F)])))
                }
                i += 3
            }
            out += "&" + enc + "-"
            pending = []
        }
        for scalar in s.unicodeScalars {
            if scalar.value >= 0x20 && scalar.value < 0x7F {
                flush()
                out += scalar == "&" ? "&-" : String(scalar)
            } else {
                pending.append(contentsOf: Array(String(scalar).utf16))
            }
        }
        flush()
        return out
    }
}
