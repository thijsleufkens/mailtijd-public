import Foundation

// TAAK VOOR WORKER: implementeer de vier functies hieronder. Signaturen niet wijzigen.

/// Quoted-printable (RFC 2045 §6.7).
public enum QuotedPrintable {
    /// Decodeert naar bytes. Zachte regelafbreking ("=" aan het eind van een regel, met
    /// "\r\n" of "\n") verdwijnt. Hex mag hoofd- of kleine letters zijn. Een ongeldige
    /// reeks (bv. "=ZZ" of een "=" vlak voor het einde) blijft letterlijk staan.
    public static func decode(_ input: String) -> [UInt8] {
        let bytes = Array(input.utf8)
        var out = [UInt8]()
        out.reserveCapacity(bytes.count)
        var i = 0
        while i < bytes.count {
            let b = bytes[i]
            if b != 0x3D { // niet '='
                out.append(b)
                i += 1
                continue
            }
            // '=' gevonden
            if i + 1 < bytes.count {
                let next = bytes[i + 1]
                if next == 0x0A { // "=<LF>": zachte afbreking
                    i += 2
                    continue
                }
                if next == 0x0D, i + 2 < bytes.count, bytes[i + 2] == 0x0A { // "=<CRLF>"
                    i += 3
                    continue
                }
                if i + 2 < bytes.count,
                   let hi = QuotedPrintable.hexValue(bytes[i + 1]),
                   let lo = QuotedPrintable.hexValue(bytes[i + 2]) {
                    out.append(hi << 4 | lo)
                    i += 3
                    continue
                }
            }
            // ongeldig: '=' letterlijk bewaren
            out.append(b)
            i += 1
        }
        return out
    }

    fileprivate static func hexValue(_ byte: UInt8) -> UInt8? {
        switch byte {
        case 0x30...0x39: return byte - 0x30
        case 0x41...0x46: return byte - 0x41 + 10
        case 0x61...0x66: return byte - 0x61 + 10
        default: return nil
        }
    }
}

/// Base64 zoals het in mail voorkomt: met regeleinden, spaties en soms zonder padding.
public enum Base64Lenient {
    /// Negeert alle tekens buiten het base64-alfabet (A-Z a-z 0-9 + / =), vult ontbrekende
    /// padding aan. Geeft lege array bij volledig ongeldige invoer.
    public static func decode(_ input: String) -> [UInt8] {
        var clean = input.unicodeScalars.filter {
            ($0 >= "A" && $0 <= "Z") || ($0 >= "a" && $0 <= "z") || ($0 >= "0" && $0 <= "9") || $0 == "+" || $0 == "/"
        }.map(Character.init).reduce(into: "") { $0.append($1) }
        // Eén los teken in de laatste groep kan nooit een byte zijn
        if clean.count % 4 == 1 { clean.removeLast() }
        while clean.count % 4 != 0 { clean.append("=") }
        return Data(base64Encoded: clean).map { Array($0) } ?? []
    }
}


/// Tekensets omzetten naar String.
public enum Charset {
    /// windows-1252, 0x80–0x9F. Niet-toegewezen posities vallen terug op het
    /// corresponderende C1-regelbesturingsteken.
    static let windows1252Table: [UInt32?] = [
        0x20AC, nil,    0x201A, 0x0192, 0x201E, 0x2026, 0x2020, 0x2021, // 0x80–0x87
        0x02C6, 0x2030, 0x0160, 0x2039, 0x0152, nil,    0x017D, nil,    // 0x88–0x8F
        nil,    0x2018, 0x2019, 0x201C, 0x201D, 0x2022, 0x2013, 0x2014, // 0x90–0x97
        0x02DC, 0x2122, 0x0161, 0x203A, 0x0153, nil,    0x017E, 0x0178, // 0x98–0x9F
    ]

    /// De 8 tekens waarin iso-8859-15 van iso-8859-1 afwijkt.
    static let latin9Overrides: [UInt8: UInt32] = [
        0xA4: 0x20AC, // €
        0xA6: 0x0160, // Š
        0xA8: 0x0161, // š
        0xB4: 0x017D, // Ž
        0xB5: 0x017E, // ž
        0xBC: 0x0152, // Œ
        0xBD: 0x0153, // œ
        0xBE: 0x0178, // Ÿ
    ]

    /// Ondersteunt minimaal (hoofdletterongevoelig, ook met aanhalingstekens eromheen):
    /// utf-8/utf8, us-ascii/ascii, iso-8859-1/latin1, iso-8859-15/latin-9,
    /// windows-1252/cp1252. iso-8859-15 en windows-1252 zelf via een tabel implementeren
    /// (Foundation op Linux kent ze niet betrouwbaar).
    /// Onbekend of nil: probeer utf-8; lukt dat niet, val terug op windows-1252.
    /// Ongeldige utf-8 bij charset utf-8: ook terugvallen op windows-1252.
    public static func decode(_ bytes: [UInt8], charset: String?) -> String {
        let normalized = Charset.normalize(charset)
        switch normalized {
        case "utf8":
            return String(bytes: bytes, encoding: .utf8) ?? Charset.windows1252(bytes)
        case "usascii", "ascii":
            if let s = String(bytes: bytes, encoding: .ascii) { return s }
            return Charset.latin1(bytes) // asceii-fout: netjes doorklikken naar latin1-achtig
        case "iso88591", "latin1":
            return Charset.latin1(bytes)
        case "iso885915", "latin9":
            return Charset.latin9(bytes)
        case "windows1252", "cp1252":
            return Charset.windows1252(bytes)
        default:
            // onbekend of nil
            return String(bytes: bytes, encoding: .utf8) ?? Charset.windows1252(bytes)
        }
    }

    private static func normalize(_ charset: String?) -> String {
        guard let charset else { return "" }
        let lowered = charset.lowercased()
        var stripped = ""
        for scalar in lowered.unicodeScalars {
            // quotes, streepjes, underscores en spaties weglaten voor vergelijking
            if scalar == "\"" || scalar == "'" || scalar == "-" || scalar == "_" || scalar == " " {
                continue
            }
            stripped.unicodeScalars.append(scalar)
        }
        return stripped
    }

    private static func scalarString(_ bytes: [UInt8], _ map: (UInt8) -> UInt32) -> String {
        var result = String()
        result.reserveCapacity(bytes.count)
        for byte in bytes {
            if let scalar = Unicode.Scalar(map(byte)) {
                result.unicodeScalars.append(scalar)
            }
        }
        return result
    }

    private static func latin1(_ bytes: [UInt8]) -> String {
        scalarString(bytes) { UInt32($0) }
    }

    private static func latin9(_ bytes: [UInt8]) -> String {
        scalarString(bytes) { byte in
            latin9Overrides[byte] ?? UInt32(byte)
        }
    }

    private static func windows1252(_ bytes: [UInt8]) -> String {
        scalarString(bytes) { byte in
            if byte >= 0x80, byte <= 0x9F {
                return windows1252Table[Int(byte) - 0x80] ?? UInt32(byte)
            }
            return UInt32(byte)
        }
    }
}

/// RFC 2047 encoded-words in headers, bv. "=?UTF-8?Q?Caf=C3=A9?=".
public enum EncodedWord {
    /// Vervangt elk encoded-word door de gedecodeerde tekst. Encoding B of Q,
    /// hoofdletterongevoelig. In Q is "_" een spatie. Witruimte tússen twee
    /// opeenvolgende encoded-words verdwijnt; witruimte naast gewone tekst blijft.
    /// Een optionele taal-suffix in de charset ("UTF-8*nl") wordt genegeerd.
    /// Kapotte encoded-words blijven letterlijk staan.
    public static func decode(_ header: String) -> String {
        let pattern = "=\\?([A-Za-z0-9!%+*_^{}~;-]+)(?:\\*[A-Za-z0-9-]+)?\\?([bBqQ])\\?([^?]*?)\\?="
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return header }
        let nsHeader = header as NSString
        let matches = regex.matches(in: header, range: NSRange(location: 0, length: nsHeader.length))
        guard !matches.isEmpty else { return header }

        var result = ""
        var pos = 0
        for match in matches {
            let start = match.range(at: 0).location
            let end = start + match.range(at: 0).length
            if start > pos {
                let gap = nsHeader.substring(with: NSRange(location: pos, length: start - pos))
                // witruimte tussen twee opeenvolgende encoded-words verdwijnt
                if gap.allSatisfy({ $0.isWhitespace }) {
                    // weglaten
                } else {
                    result += gap
                }
            }
            let charsetName = match.range(at: 1)
            let encodingRange = match.range(at: 2)
            let textRange = match.range(at: 3)
            let charset = nsHeader.substring(with: charsetName)
            let encoding = nsHeader.substring(with: encodingRange).lowercased()
            let text = nsHeader.substring(with: textRange)
            let bytes = (encoding == "b") ? Base64Lenient.decode(text) : quotedPrintableQ(text)
            result += Charset.decode(bytes, charset: charset)
            pos = end
        }
        if pos < nsHeader.length {
            result += nsHeader.substring(from: pos)
        }
        return result
    }

    private static func quotedPrintableQ(_ text: String) -> [UInt8] {
        let bytes = Array(text.utf8)
        var out = [UInt8]()
        var i = 0
        while i < bytes.count {
            let b = bytes[i]
            if b == 0x5F { // '_'
                out.append(0x20)
                i += 1
            } else if b == 0x3D, i + 2 < bytes.count,
                      let hi = QuotedPrintable.hexValue(bytes[i + 1]),
                      let lo = QuotedPrintable.hexValue(bytes[i + 2]) {
                out.append(hi << 4 | lo)
                i += 3
            } else {
                out.append(b)
                i += 1
            }
        }
        return out
    }
}