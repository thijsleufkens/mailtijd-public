import Foundation

/// Een uitgaand bericht.
public struct OutgoingMessage: Sendable {
    public var from: EmailAddress
    public var to: [EmailAddress]
    public var cc: [EmailAddress]
    public var bcc: [EmailAddress]
    public var subject: String
    public var body: String
    public var inReplyTo: String?
    public var references: [String]
    public var attachments: [(filename: String, mimeType: String, data: [UInt8])]
    /// Agendadeel voor iMIP (bv. METHOD:REPLY op een uitnodiging), inline als text/calendar.
    public var calendar: (method: String, ics: String)?
    /// Opgemaakte versie van `body`. Plaatjes verwijzen met `cid:` naar `inlineImages`.
    public var html: String?
    /// Plaatjes in de tekst (multipart/related), met hun Content-ID zonder <>.
    public var inlineImages: [(contentID: String, mimeType: String, data: [UInt8])] = []

    public init(from: EmailAddress, to: [EmailAddress], cc: [EmailAddress] = [], bcc: [EmailAddress] = [], subject: String, body: String, inReplyTo: String? = nil, references: [String] = [], attachments: [(filename: String, mimeType: String, data: [UInt8])] = []) {
        self.from = from
        self.to = to
        self.cc = cc
        self.bcc = bcc
        self.subject = subject
        self.body = body
        self.inReplyTo = inReplyTo
        self.references = references
        self.attachments = attachments
    }

    /// Alle ontvangers voor SMTP (Bcc staat niet in de headers).
    public var envelopeRecipients: [String] {
        var seen = Set<String>()
        return (to + cc + bcc).map(\.address).filter { seen.insert($0.lowercased()).inserted }
    }
}

public enum MessageBuilder {
    /// Bouwt een RFC 5322-bericht. Tekst als UTF-8 quoted-printable; bijlagen base64 in multipart/mixed.
    /// `date` en `messageID` zijn injecteerbaar voor tests.
    public static func build(_ m: OutgoingMessage, date: Date = Date(), messageID: String? = nil, timeZone: TimeZone = .current) -> (bytes: [UInt8], messageID: String) {
        let domain = m.from.address.split(separator: "@").last.map(String.init) ?? "mailtijd.local"
        let mid = messageID ?? "<\(UUID().uuidString.lowercased())@\(domain)>"
        var h: [String] = []
        h.append("From: \(m.from.headerValue)")
        if !m.to.isEmpty { h.append("To: \(m.to.map(\.headerValue).joined(separator: ",\r\n "))") }
        if !m.cc.isEmpty { h.append("Cc: \(m.cc.map(\.headerValue).joined(separator: ",\r\n "))") }
        h.append("Subject: \(HeaderEncoding.encodeText(m.subject))")
        h.append("Date: \(MailDate.format(date, timeZone: timeZone))")
        h.append("Message-ID: \(mid)")
        if let r = m.inReplyTo { h.append("In-Reply-To: \(r)") }
        if !m.references.isEmpty { h.append("References: \(m.references.joined(separator: "\r\n "))") }
        h.append("MIME-Version: 1.0")
        h.append("User-Agent: Mailtijd")

        let textPart = [
            "Content-Type: text/plain; charset=utf-8",
            "Content-Transfer-Encoding: quoted-printable",
            "",
            encodeQuotedPrintable(m.body),
        ].joined(separator: "\r\n")

        // Opbouw (van binnen naar buiten):
        //   alternative( text/plain, related( text/html, plaatjes… ), text/calendar )
        //   mixed( dat, bijlagen… )   — alleen als er bijlagen zijn.
        var content = textPart
        var alternatives = [textPart]
        if let html = m.html {
            var htmlPart = [
                "Content-Type: text/html; charset=utf-8",
                "Content-Transfer-Encoding: quoted-printable",
                "",
                encodeQuotedPrintable(html),
            ].joined(separator: "\r\n")
            if !m.inlineImages.isEmpty {
                var parts = [htmlPart]
                for img in m.inlineImages {
                    let ext = img.mimeType.split(separator: "/").last.map(String.init) ?? "bin"
                    parts.append([
                        "Content-Type: \(img.mimeType)",
                        "Content-Transfer-Encoding: base64",
                        "Content-ID: <\(img.contentID)>",
                        "Content-Disposition: inline; filename=\"\(img.contentID).\(ext)\"",
                        "",
                        wrap(Data(img.data).base64EncodedString(), width: 76),
                    ].joined(separator: "\r\n"))
                }
                htmlPart = multipart("related", parts, extra: "; type=\"text/html\"")
            }
            alternatives.append(htmlPart)
        }
        if let cal = m.calendar {
            alternatives.append([
                "Content-Type: text/calendar; charset=utf-8; method=\(cal.method)",
                "Content-Transfer-Encoding: base64",
                "",
                wrap(Data(cal.ics.utf8).base64EncodedString(), width: 76),
            ].joined(separator: "\r\n"))
        }
        if alternatives.count > 1 { content = multipart("alternative", alternatives) }

        if !m.attachments.isEmpty {
            var parts = [content]
            for a in m.attachments {
                let name = HeaderEncoding.encodePhrase(a.filename)
                let quotedName = name.hasPrefix("\"") || name.hasPrefix("=?") ? name : "\"\(name)\""
                parts.append([
                    "Content-Type: \(a.mimeType); name=\(quotedName)",
                    "Content-Disposition: attachment; filename=\(quotedName)",
                    "Content-Transfer-Encoding: base64",
                    "",
                    wrap(Data(a.data).base64EncodedString(), width: 76),
                ].joined(separator: "\r\n"))
            }
            content = multipart("mixed", parts)
        }
        // `content` begint met zijn eigen Content-Type-regel(s); die horen bij de berichtkop.
        let out = h.joined(separator: "\r\n") + "\r\n" + content
        return (Array(out.utf8) + [0x0D, 0x0A], mid)
    }

    /// Een multipart-deel: kopregel, lege regel, de delen met grenzen.
    static func multipart(_ subtype: String, _ parts: [String], extra: String = "") -> String {
        let boundary = "=_mailtijd_" + UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(20)
        var out = "Content-Type: multipart/\(subtype); boundary=\"\(boundary)\"\(extra)\r\n\r\n"
        for p in parts { out += "--\(boundary)\r\n\(p)\r\n" }
        out += "--\(boundary)--"
        return out
    }

    static func wrap(_ s: String, width: Int) -> String {
        var lines: [Substring] = []
        var i = s.startIndex
        while i < s.endIndex {
            let e = s.index(i, offsetBy: width, limitedBy: s.endIndex) ?? s.endIndex
            lines.append(s[i..<e])
            i = e
        }
        return lines.joined(separator: "\r\n")
    }

    /// Quoted-printable met regels van max 76 tekens en CRLF-regeleinden.
    public static func encodeQuotedPrintable(_ text: String) -> String {
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        var outLines: [String] = []
        for line in normalized.split(separator: "\n", omittingEmptySubsequences: false) {
            var encoded: [String] = []
            let bytes = Array(line.utf8)
            for (idx, b) in bytes.enumerated() {
                let isLast = idx == bytes.count - 1
                let safe = (b >= 33 && b <= 126 && b != UInt8(ascii: "=")) || ((b == 0x20 || b == 0x09) && !isLast)
                encoded.append(safe ? String(UnicodeScalar(b)) : String(format: "=%02X", b))
            }
            // Zachte afbreking op 75 tekens + "=", zonder een =XX-reeks te splitsen
            var current = ""
            var wrapped: [String] = []
            for token in encoded {
                if current.count + token.count > 75 {
                    wrapped.append(current + "=")
                    current = ""
                }
                current += token
            }
            wrapped.append(current)
            outLines.append(wrapped.joined(separator: "\r\n"))
        }
        return outLines.joined(separator: "\r\n")
    }

    /// Onderwerp voor een antwoord: één "Re: ", ook als er al "RE:", "Antw:" of "Re[2]:" staat.
    public static func replySubject(_ s: String) -> String {
        let stripped = s.replacingOccurrences(of: "^((re|antw|aw|sv)(\\[\\d+\\])?:\\s*)+", with: "", options: [.regularExpression, .caseInsensitive])
        return "Re: " + stripped
    }

    public static func forwardSubject(_ s: String) -> String {
        let stripped = s.replacingOccurrences(of: "^((fwd?|fw|doorst)(\\[\\d+\\])?:\\s*)+", with: "", options: [.regularExpression, .caseInsensitive])
        return "Fwd: " + stripped
    }

    /// Citaat onder een antwoord, in de vorm die Nederlandse clients gebruiken.
    /// "Op 18 dec 2026 om 16:12 schreef Renée <renee@klant.nl>:"
    public static func replyAttribution(original: ParsedMessage, locale: Locale = Locale(identifier: "nl_NL"), timeZone: TimeZone = .current) -> String {
        let f = DateFormatter()
        f.locale = locale
        f.timeZone = timeZone
        f.dateFormat = "d MMM yyyy 'om' HH:mm"
        let when = original.date.map(f.string(from:)) ?? "een eerder moment"
        let who = original.from.first.map { $0.name.map { "\($0) <\(original.from[0].address)>" } ?? $0.address } ?? "iemand"
        return "Op \(when) schreef \(who):"
    }

    public static func quotedReplyBody(original: ParsedMessage, locale: Locale = Locale(identifier: "nl_NL"), timeZone: TimeZone = .current) -> String {
        let text = original.plainText ?? original.html.map(HTMLText.toPlain) ?? ""
        let quoted = text.replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n", omittingEmptySubsequences: false).map { "> " + $0 }.joined(separator: "\n")
        return "\n\n" + replyAttribution(original: original, locale: locale, timeZone: timeZone) + "\n" + quoted
    }
}
