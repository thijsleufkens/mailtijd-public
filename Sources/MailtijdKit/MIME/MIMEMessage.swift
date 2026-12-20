import Foundation

/// Headers van een bericht of MIME-deel, ontvouwd, in volgorde.
public struct MIMEHeaders: Sendable, Equatable {
    public var fields: [(name: String, value: String)]

    public init(fields: [(name: String, value: String)] = []) {
        self.fields = fields
    }

    public static func == (a: MIMEHeaders, b: MIMEHeaders) -> Bool {
        a.fields.map(\.name) == b.fields.map(\.name) && a.fields.map(\.value) == b.fields.map(\.value)
    }

    /// Eerste waarde (ruw, niet RFC 2047-gedecodeerd).
    public subscript(name: String) -> String? {
        fields.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }?.value
    }

    public func all(_ name: String) -> [String] {
        fields.filter { $0.name.caseInsensitiveCompare(name) == .orderedSame }.map(\.value)
    }

    /// Gedecodeerde waarde voor weergave.
    public func text(_ name: String) -> String? {
        self[name].map(EncodedWord.decode)
    }

    static func parse(_ bytes: ArraySlice<UInt8>) -> MIMEHeaders {
        var fields: [(String, String)] = []
        // Headers zijn in de praktijk soms 8-bit UTF-8 of latin1; Charset.decode valt netjes terug.
        let text = Charset.decode(Array(bytes), charset: nil)
        var current: (String, String)?
        for rawLine in text.split(omittingEmptySubsequences: false, whereSeparator: { $0 == "\n" || $0 == "\r\n" }) {
            var line = Substring(rawLine)
            if line.hasSuffix("\r") { line = line.dropLast() }
            if line.isEmpty { continue }
            if line.first == " " || line.first == "\t" {
                if current != nil { current!.1 += " " + line.trimmingCharacters(in: .whitespaces) }
                continue
            }
            if let c = current { fields.append(c) }
            guard let colon = line.firstIndex(of: ":") else { current = nil; continue }
            current = (String(line[..<colon]).trimmingCharacters(in: .whitespaces),
                       String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespaces))
        }
        if let c = current { fields.append(c) }
        return MIMEHeaders(fields: fields.map { (name: $0.0, value: $0.1) })
    }
}

/// Een waarde met parameters, zoals `text/plain; charset="utf-8"` of `attachment; filename=x.pdf`.
public struct HeaderValueWithParams: Sendable, Equatable {
    public var value: String
    public var params: [String: String]

    public static func parse(_ raw: String) -> HeaderValueWithParams {
        let pieces = splitParams(raw)
        let value = (pieces.first ?? "").trimmingCharacters(in: .whitespaces).lowercased()
        var simple: [String: String] = [:]
        var continuations: [String: [(Int, String, Bool)]] = [:]
        for p in pieces.dropFirst() {
            guard let eq = p.firstIndex(of: "=") else { continue }
            var key = p[..<eq].trimmingCharacters(in: .whitespaces).lowercased()
            var val = p[p.index(after: eq)...].trimmingCharacters(in: .whitespaces)
            if val.hasPrefix("\"") && val.hasSuffix("\"") && val.count >= 2 {
                val = String(val.dropFirst().dropLast()).replacingOccurrences(of: "\\\"", with: "\"").replacingOccurrences(of: "\\\\", with: "\\")
            }
            // RFC 2231: name*=charset''waarde, name*0=..., name*1*=...
            var extended = false
            if key.hasSuffix("*") { extended = true; key.removeLast() }
            if let star = key.lastIndex(of: "*"), let idx = Int(key[key.index(after: star)...]) {
                let base = String(key[..<star])
                continuations[base, default: []].append((idx, val, extended))
            } else if extended {
                simple[key] = decode2231(val, first: true)
            } else {
                simple[key] = val
            }
        }
        for (base, parts) in continuations where simple[base] == nil {
            let sorted = parts.sorted { $0.0 < $1.0 }
            var bytes: [UInt8] = []
            var charset: String?
            for (i, part) in sorted.enumerated() {
                if part.2 {
                    var v = part.1
                    if i == 0, let (cs, rest) = split2231Charset(v) { charset = cs; v = rest }
                    bytes += percentDecode(v)
                } else {
                    bytes += Array(part.1.utf8)
                }
            }
            simple[base] = Charset.decode(bytes, charset: charset)
        }
        // Encoded-words in bestandsnamen (veelvoorkomend, hoewel niet volgens de standaard)
        for (k, v) in simple where v.contains("=?") { simple[k] = EncodedWord.decode(v) }
        return HeaderValueWithParams(value: value, params: simple)
    }

    static func split2231Charset(_ v: String) -> (String, String)? {
        let parts = v.split(separator: "'", maxSplits: 2, omittingEmptySubsequences: false)
        guard parts.count == 3 else { return nil }
        return (String(parts[0]), String(parts[2]))
    }

    static func decode2231(_ v: String, first: Bool) -> String {
        if let (cs, rest) = split2231Charset(v) { return Charset.decode(percentDecode(rest), charset: cs) }
        return Charset.decode(percentDecode(v), charset: nil)
    }

    static func percentDecode(_ s: String) -> [UInt8] {
        var out: [UInt8] = []
        let b = Array(s.utf8)
        var i = 0
        while i < b.count {
            if b[i] == UInt8(ascii: "%"), i + 2 < b.count, let v = UInt8(String(decoding: b[(i + 1)...(i + 2)], as: UTF8.self), radix: 16) {
                out.append(v)
                i += 3
            } else {
                out.append(b[i])
                i += 1
            }
        }
        return out
    }

    /// Splitst op ';' buiten aanhalingstekens.
    static func splitParams(_ s: String) -> [String] {
        var out: [String] = []
        var cur = ""
        var inQuote = false
        var escape = false
        for ch in s {
            if escape { cur.append(ch); escape = false; continue }
            if ch == "\\" && inQuote { cur.append(ch); escape = true; continue }
            if ch == "\"" { inQuote.toggle() }
            if ch == ";" && !inQuote { out.append(cur); cur = ""; continue }
            cur.append(ch)
        }
        out.append(cur)
        return out
    }
}

public struct MIMEPart: Sendable {
    public var headers: MIMEHeaders
    public var contentType: String        // bv. "text/plain", altijd kleine letters
    public var contentTypeParams: [String: String]
    /// Ruwe body (nog transfer-gecodeerd) voor bladeren; leeg voor multiparts.
    public var rawBody: [UInt8]
    public var children: [MIMEPart]

    public var isMultipart: Bool { contentType.hasPrefix("multipart/") }

    public var transferEncoding: String {
        (headers["Content-Transfer-Encoding"] ?? "7bit").trimmingCharacters(in: .whitespaces).lowercased()
    }

    public var disposition: HeaderValueWithParams? {
        headers["Content-Disposition"].map(HeaderValueWithParams.parse)
    }

    public var filename: String? {
        disposition?.params["filename"] ?? contentTypeParams["name"]
    }

    public var contentID: String? {
        guard var id = headers["Content-ID"]?.trimmingCharacters(in: .whitespaces) else { return nil }
        if id.hasPrefix("<") && id.hasSuffix(">") { id = String(id.dropFirst().dropLast()) }
        return id
    }

    /// Body na transfer-decodering.
    public var decodedBody: [UInt8] {
        switch transferEncoding {
        case "base64": return Base64Lenient.decode(String(decoding: rawBody, as: UTF8.self))
        case "quoted-printable": return QuotedPrintable.decode(String(decoding: rawBody, as: UTF8.self))
        default: return rawBody
        }
    }

    /// Tekst van een text/*-deel, in de juiste tekenset.
    public var text: String {
        Charset.decode(decodedBody, charset: contentTypeParams["charset"])
    }

    public static func parse(_ bytes: [UInt8]) -> MIMEPart {
        parse(bytes[...], defaultType: "text/plain")
    }

    static func parse(_ bytes: ArraySlice<UInt8>, defaultType: String) -> MIMEPart {
        let (headerBytes, body) = splitHeaderBody(bytes)
        let headers = MIMEHeaders.parse(headerBytes)
        let ct = headers["Content-Type"].map(HeaderValueWithParams.parse)
        var type = ct?.value ?? defaultType
        if !type.contains("/") { type = defaultType }
        let params = ct?.params ?? [:]
        if type.hasPrefix("multipart/"), let boundary = params["boundary"], !boundary.isEmpty {
            let childDefault = type == "multipart/digest" ? "message/rfc822" : "text/plain"
            let children = splitMultipart(body, boundary: boundary).map { parse($0, defaultType: childDefault) }
            return MIMEPart(headers: headers, contentType: type, contentTypeParams: params, rawBody: [], children: children)
        }
        return MIMEPart(headers: headers, contentType: type, contentTypeParams: params, rawBody: Array(body), children: [])
    }

    static func splitHeaderBody(_ b: ArraySlice<UInt8>) -> (ArraySlice<UInt8>, ArraySlice<UInt8>) {
        var i = b.startIndex
        // Body begint direct met een lege regel: geen headers
        if b.starts(with: [0x0D, 0x0A]) { return (b[b.startIndex..<b.startIndex], b[(b.startIndex + 2)...]) }
        if b.first == 0x0A { return (b[b.startIndex..<b.startIndex], b[(b.startIndex + 1)...]) }
        while i < b.endIndex {
            if b[i] == 0x0A {
                let next = i + 1
                if next < b.endIndex && b[next] == 0x0A { return (b[..<i], b[(next + 1)...]) }
                if next + 1 < b.endIndex && b[next] == 0x0D && b[next + 1] == 0x0A { return (b[..<i], b[(next + 2)...]) }
            }
            i += 1
        }
        return (b, b[b.endIndex...])
    }

    /// Splitst een multipart-body op `--boundary`-regels.
    static func splitMultipart(_ body: ArraySlice<UInt8>, boundary: String) -> [ArraySlice<UInt8>] {
        let delim = Array(("--" + boundary).utf8)
        var parts: [ArraySlice<UInt8>] = []
        var partStart: Int?
        var lineStart = body.startIndex
        while lineStart < body.endIndex {
            let lineEnd = body[lineStart...].firstIndex(of: 0x0A) ?? body.endIndex
            let line = body[lineStart..<lineEnd]
            if line.starts(with: delim) {
                let after = line.dropFirst(delim.count)
                let isClose = after.starts(with: [0x2D, 0x2D])
                let restIsBlank = after.dropFirst(isClose ? 2 : 0).allSatisfy { $0 == 0x20 || $0 == 0x09 || $0 == 0x0D }
                if restIsBlank {
                    if let s = partStart {
                        // regeleinde vóór de boundary hoort bij de boundary
                        var e = lineStart
                        if e > s && body[e - 1] == 0x0A { e -= 1 }
                        if e > s && body[e - 1] == 0x0D { e -= 1 }
                        parts.append(body[s..<max(s, e)])
                    }
                    if isClose { return parts }
                    partStart = min(lineEnd + 1, body.endIndex)
                }
            }
            lineStart = lineEnd + 1
        }
        if let s = partStart, s < body.endIndex { parts.append(body[s...]) }
        return parts
    }
}

public struct MailAttachment: Sendable, Identifiable, Hashable {
    public var id: String
    public var filename: String
    public var mimeType: String
    public var data: [UInt8]
    public var contentID: String?
    public var isInline: Bool
}

/// Het bericht zoals de lezer het nodig heeft.
public struct ParsedMessage: Sendable {
    public var headers: MIMEHeaders
    public var root: MIMEPart
    public var plainText: String?
    public var html: String?
    public var attachments: [MailAttachment]

    public var subject: String { headers.text("Subject") ?? "" }
    public var from: [EmailAddress] { AddressParser.parseList(headers.text("From") ?? "") }
    public var to: [EmailAddress] { AddressParser.parseList(headers.text("To") ?? "") }
    public var cc: [EmailAddress] { AddressParser.parseList(headers.text("Cc") ?? "") }
    public var replyTo: [EmailAddress] { AddressParser.parseList(headers.text("Reply-To") ?? "") }
    public var date: Date? { headers["Date"].flatMap(MailDate.parse) }
    public var messageID: String? { headers["Message-ID"]?.trimmingCharacters(in: .whitespaces) }
    public var references: [String] {
        (headers["References"] ?? "").split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init).filter { $0.hasPrefix("<") }
    }
    /// Hoe je je afmeldt (RFC 2369/8058), voor een "Afmelden"-knop.
    public var unsubscribe: Unsubscribe? {
        Unsubscribe.parse(listUnsubscribe: headers["List-Unsubscribe"], listUnsubscribePost: headers["List-Unsubscribe-Post"])
    }

    /// Bijlagen die de gebruiker als bijlage ziet (inline-afbeeldingen in HTML niet).
    public var visibleAttachments: [MailAttachment] { attachments.filter { !$0.isInline } }

    public static func parse(_ bytes: [UInt8]) -> ParsedMessage {
        let root = MIMEPart.parse(bytes)
        var plain: String?
        var html: String?
        var attachments: [MailAttachment] = []
        var counter = 0
        walk(root, inRelated: false, inAlternative: false, plain: &plain, html: &html, attachments: &attachments, counter: &counter)
        // Een inline-deel met Content-ID dat in de HTML voorkomt blijft inline; de rest wordt zichtbaar.
        if let h = html?.lowercased() {
            for i in attachments.indices where attachments[i].isInline {
                if let cid = attachments[i].contentID, h.contains("cid:" + cid.lowercased()) { continue }
                attachments[i].isInline = false
            }
        } else {
            for i in attachments.indices { attachments[i].isInline = false }
        }
        return ParsedMessage(headers: root.headers, root: root, plainText: plain, html: html, attachments: attachments)
    }

    static func walk(_ part: MIMEPart, inRelated: Bool, inAlternative: Bool, plain: inout String?, html: inout String?, attachments: inout [MailAttachment], counter: inout Int) {
        if part.isMultipart {
            let related = part.contentType == "multipart/related"
            let alternative = part.contentType == "multipart/alternative"
            for child in part.children {
                walk(child, inRelated: related || inRelated, inAlternative: alternative, plain: &plain, html: &html, attachments: &attachments, counter: &counter)
            }
            return
        }
        let disp = part.disposition?.value
        let isAttachment = disp == "attachment" || (part.filename != nil && !part.contentType.hasPrefix("text/"))
        if !isAttachment {
            if part.contentType == "text/plain" && plain == nil { plain = part.text; return }
            if part.contentType == "text/html" && html == nil { html = part.text; return }
            if part.contentType.hasPrefix("text/") && !inAlternative, part.filename == nil {
                // extra tekstdelen (bv. een tweede text/plain na een bijlage) achteraan plakken
                if part.contentType == "text/plain", let p = plain { plain = p + "\n\n" + part.text; return }
            }
        }
        counter += 1
        let name = part.filename ?? defaultName(for: part.contentType, index: counter)
        attachments.append(MailAttachment(
            id: "\(counter)",
            filename: name,
            mimeType: part.contentType,
            data: part.decodedBody,
            contentID: part.contentID,
            isInline: part.contentID != nil && disp != "attachment"
        ))
    }

    static func defaultName(for type: String, index: Int) -> String {
        switch type {
        case "message/rfc822": return "doorgestuurd-bericht-\(index).eml"
        case "text/calendar": return "uitnodiging.ics"
        case "image/png": return "afbeelding-\(index).png"
        case "image/jpeg": return "afbeelding-\(index).jpg"
        default: return "bijlage-\(index)"
        }
    }

    /// Korte voorvertoning voor de lijst.
    public var preview: String {
        let source = plainText ?? html.map(HTMLText.toPlain) ?? ""
        return HTMLText.collapse(QuoteStripper.withoutQuotes(source), limit: 200)
    }

    /// Een agenda-uitnodiging (text/calendar), als die in het bericht zit.
    public var calendarInvite: String? {
        func find(_ p: MIMEPart) -> String? {
            if p.contentType == "text/calendar" { return p.text }
            for c in p.children { if let s = find(c) { return s } }
            return nil
        }
        return find(root)
    }
}

/// HTML terugbrengen tot leesbare tekst (voor previews en citaten).
public enum HTMLText {
    public static func toPlain(_ html: String) -> String {
        var s = html
        for tag in ["style", "script", "head", "title"] {
            s = s.replacingOccurrences(of: "<\(tag)[^>]*>[\\s\\S]*?</\(tag)>", with: " ", options: [.regularExpression, .caseInsensitive])
        }
        s = s.replacingOccurrences(of: "<!--[\\s\\S]*?-->", with: "", options: .regularExpression)
        s = s.replacingOccurrences(of: "<(br|/p|/div|/tr|/li|/h[1-6])[^>]*>", with: "\n", options: [.regularExpression, .caseInsensitive])
        s = s.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
        return decodeEntities(s)
    }

    static let entities: [String: String] = [
        "amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": " ",
        "euro": "€", "eacute": "é", "euml": "ë", "iuml": "ï", "ouml": "ö", "uuml": "ü",
        "egrave": "è", "agrave": "à", "ccedil": "ç", "hellip": "…", "mdash": "—", "ndash": "–",
        "lsquo": "‘", "rsquo": "’", "ldquo": "“", "rdquo": "”", "zwnj": "", "copy": "©", "reg": "®",
    ]

    public static func decodeEntities(_ s: String) -> String {
        guard s.contains("&") else { return s }
        var out = ""
        var i = s.startIndex
        while i < s.endIndex {
            if s[i] == "&", let semi = s[i...].prefix(12).firstIndex(of: ";") {
                let name = String(s[s.index(after: i)..<semi])
                var replacement: String?
                if name.hasPrefix("#x") || name.hasPrefix("#X") {
                    replacement = UInt32(name.dropFirst(2), radix: 16).flatMap(UnicodeScalar.init).map { String(Character($0)) }
                } else if name.hasPrefix("#") {
                    replacement = UInt32(name.dropFirst()).flatMap(UnicodeScalar.init).map { String(Character($0)) }
                } else {
                    replacement = entities[name.lowercased()]
                }
                if let r = replacement {
                    out += r
                    i = s.index(after: semi)
                    continue
                }
            }
            out.append(s[i])
            i = s.index(after: i)
        }
        return out
    }

    /// Witruimte samenvoegen en afkappen.
    public static func collapse(_ s: String, limit: Int) -> String {
        let words = s.split(whereSeparator: { $0.isWhitespace })
        var out = ""
        for w in words {
            if out.count + w.count + 1 > limit { break }
            if !out.isEmpty { out += " " }
            out += w
        }
        return out
    }
}

/// Geciteerde tekst herkennen, voor previews en het inklappen van citaten.
public enum QuoteStripper {
    static let markers = [
        "^Op .{5,120} schreef .{1,120}:\\s*$",
        "^On .{5,120} wrote:\\s*$",
        "^-{2,} ?(Original Message|Oorspronkelijk bericht|Doorgestuurd bericht|Forwarded message) ?-{2,}",
        "^(Van|From): .+$",
    ]

    /// Alles vóór het eerste citaat-kenmerk.
    public static func withoutQuotes(_ text: String) -> String {
        var kept: [Substring] = []
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n")
        for line in normalized.split(separator: "\n", omittingEmptySubsequences: false) {
            let t = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if t.hasPrefix(">") { break }
            if markers.contains(where: { t.range(of: $0, options: [.regularExpression, .caseInsensitive]) != nil }) { break }
            kept.append(line)
        }
        let result = kept.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        return result.isEmpty ? text : result
    }
}
