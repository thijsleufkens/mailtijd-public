import Foundation

/// Zoekopdracht met operatoren zoals in Gmail/Outlook, in het Nederlands én Engels.
public struct SearchQuery: Sendable, Equatable {
    public var from: [String] = []
    public var to: [String] = []
    public var subject: [String] = []
    /// Vrije tekst (woorden en "zinnen tussen aanhalingstekens").
    public var text: [String] = []
    public var hasAttachment = false
    /// true = alleen ongelezen, false = alleen gelezen, nil = maakt niet uit.
    public var unread: Bool?
    public var flagged: Bool?
    /// Exclusief: berichten vóór deze dag (begin van de dag).
    public var before: Date?
    /// Inclusief: berichten op of na deze dag (begin van de dag).
    public var since: Date?

    public init() {}

    public var isEmpty: Bool {
        from.isEmpty && to.isEmpty && subject.isEmpty && text.isEmpty && !hasAttachment && unread == nil && flagged == nil && before == nil && since == nil
    }

    /// Operatoren (hoofdletterongevoelig, waarde mag tussen aanhalingstekens met spaties):
    /// - `van:` / `from:`  → from
    /// - `aan:` / `to:`    → to
    /// - `onderwerp:` / `subject:` → subject
    /// - `heeft:bijlage` / `has:attachment` → hasAttachment
    /// - `is:ongelezen` / `is:unread` → unread = true; `is:gelezen` / `is:read` → unread = false
    /// - `is:gemarkeerd` / `is:flagged` / `is:starred` → flagged = true
    /// - `voor:` / `before:` met `YYYY-MM-DD`, `vandaag`/`today`, `gisteren`/`yesterday` → before (begin van die dag)
    /// - `na:` / `after:` / `since:` idem → since (begin van die dag)
    /// - `"letterlijke zin"` → één text-element zonder aanhalingstekens
    /// - alle andere woorden → elk een text-element
    /// Onbekende operator (`foo:bar`) → gewoon text "foo:bar". Lege waarde (`van:`) → negeren.
    /// Datums in `calendar.timeZone`.
    public static func parse(_ s: String, now: Date, calendar: Calendar) -> SearchQuery {
        // Splitst op witruimte; een "..."-deel mag zelf spaties bevatten.
        func tokenize(_ s: String) -> [String] {
            var tokens: [String] = []
            var current = ""
            var inQuotes = false
            for ch in s {
                if ch == "\"" {
                    inQuotes.toggle()
                    current.append(ch)
                } else if ch.isWhitespace && !inQuotes {
                    if !current.isEmpty { tokens.append(current); current = "" }
                } else {
                    current.append(ch)
                }
            }
            if !current.isEmpty { tokens.append(current) }
            return tokens
        }
        func unquote(_ v: String) -> String {
            (v.count >= 2 && v.hasPrefix("\"") && v.hasSuffix("\"")) ? String(v.dropFirst().dropLast()) : v
        }
        // Begin van de dag in calendar.timeZone, opgebouwd uit jaar/maand/dag-componenten.
        func startOfDay(_ d: Date) -> Date {
            let c = calendar.dateComponents([.year, .month, .day], from: d)
            return calendar.date(from: c) ?? calendar.startOfDay(for: d)
        }
        func parseDate(_ value: String) -> Date? {
            switch value.lowercased() {
            case "vandaag", "today":
                return startOfDay(now)
            case "gisteren", "yesterday":
                guard let g = calendar.date(byAdding: .day, value: -1, to: now) else { return nil }
                return startOfDay(g)
            default:
                let delen = value.split(separator: "-")
                guard delen.count == 3,
                      let y = Int(delen[0]), let m = Int(delen[1]), let d = Int(delen[2]) else { return nil }
                return calendar.date(from: DateComponents(year: y, month: m, day: d))
            }
        }

        var q = SearchQuery()
        for token in tokenize(s) {
            // Helemaal tussen aanhalingstekens → één letterlijk tekstdeel.
            if token.count >= 2 && token.hasPrefix("\"") && token.hasSuffix("\"") {
                let inner = String(token.dropFirst().dropLast())
                if !inner.isEmpty { q.text.append(inner) }
                continue
            }
            guard let colon = token.firstIndex(of: ":") else {
                q.text.append(token)
                continue
            }
            let op = token[..<colon].lowercased()
            let value = unquote(String(token[token.index(after: colon)...]))
            if value.isEmpty { continue } // lege waarde negeren
            switch op {
            case "van", "from":
                q.from.append(value)
            case "aan", "to":
                q.to.append(value)
            case "onderwerp", "subject":
                q.subject.append(value)
            case "heeft", "has":
                if value.lowercased() == "bijlage" || value.lowercased() == "attachment" {
                    q.hasAttachment = true
                } else {
                    q.text.append(token)
                }
            case "is":
                switch value.lowercased() {
                case "ongelezen", "unread": q.unread = true
                case "gelezen", "read": q.unread = false
                case "gemarkeerd", "flagged", "starred": q.flagged = true
                default: q.text.append(token)
                }
            case "voor", "before":
                if let d = parseDate(value) { q.before = d } else { q.text.append(token) }
            case "na", "after", "since":
                if let d = parseDate(value) { q.since = d } else { q.text.append(token) }
            default:
                // Onbekende operator → gewoon tekst.
                q.text.append(token)
            }
        }
        return q
    }

    /// Criteria voor `UID SEARCH CHARSET UTF-8 <criteria>`, als commandodelen.
    /// Volgorde: FROM, TO, SUBJECT, TEXT (elk per waarde), dan UNSEEN/SEEN, FLAGGED, SINCE, BEFORE.
    /// Strings: als quoted string (`"..."`, met \\ en \" ge-escaped) zolang alles 7-bit ASCII is,
    /// anders als `.literal(utf8-bytes)`. Datums als `19-Dec-2026` (Engelse maandafkorting) in
    /// `calendar.timeZone`. hasAttachment heeft geen IMAP-criterium: dat filtert `matches` lokaal.
    /// Een lege query geeft `[.text("ALL")]`. Tussen criteria één spatie (in de `.text`-delen).
    public func imapCriteria(calendar: Calendar) -> [IMAPCommandPart] {
        let maanden = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]
        func datumString(_ d: Date) -> String {
            let c = calendar.dateComponents([.day, .month, .year], from: d)
            let m = c.month ?? 1
            let maand = (1...12).contains(m) ? maanden[m - 1] : "Jan"
            return "\(c.day ?? 1)-\(maand)-\(c.year ?? 1970)"
        }
        // Quoted string zolang alles 7-bit ASCII is, anders literal.
        func stringPart(_ s: String) -> IMAPCommandPart {
            guard s.utf8.allSatisfy({ $0 < 0x80 }) else {
                return .literal(Array(s.utf8))
            }
            var escaped = ""
            for ch in s {
                if ch == "\\" { escaped += "\\\\" }
                else if ch == "\"" { escaped += "\\\"" }
                else { escaped.append(ch) }
            }
            return .text("\"" + escaped + "\"")
        }

        var groepen: [[IMAPCommandPart]] = []
        for v in from { groepen.append([.text("FROM "), stringPart(v)]) }
        for v in to { groepen.append([.text("TO "), stringPart(v)]) }
        for v in subject { groepen.append([.text("SUBJECT "), stringPart(v)]) }
        for v in text { groepen.append([.text("TEXT "), stringPart(v)]) }
        if let unread { groepen.append([.text(unread ? "UNSEEN" : "SEEN")]) }
        if let flagged { groepen.append([.text(flagged ? "FLAGGED" : "UNFLAGGED")]) }
        if let since { groepen.append([.text("SINCE "), .text(datumString(since))]) }
        if let before { groepen.append([.text("BEFORE "), .text(datumString(before))]) }
        if groepen.isEmpty { return [.text("ALL")] }

        var parts: [IMAPCommandPart] = []
        for (i, groep) in groepen.enumerated() {
            if i > 0 { parts.append(.text(" ")) }
            parts.append(contentsOf: groep)
        }
        return parts
    }

    /// Lokaal filter op een samenvatting (voor gecachte berichten en voor hasAttachment).
    /// from/to: deel van naam of adres (hoofdletterongevoelig). subject: deel van onderwerp.
    /// text: in onderwerp, preview, naam of adres van afzender. Alle voorwaarden moeten kloppen.
    public func matches(_ m: MessageSummary) -> Bool {
        func bevat(_ hooiberg: String, _ naald: String) -> Bool {
            hooiberg.range(of: naald, options: .caseInsensitive) != nil
        }
        func adresBevat(_ adressen: [EmailAddress], _ naald: String) -> Bool {
            adressen.contains { a in
                (a.name.map { bevat($0, naald) } ?? false) || bevat(a.address, naald)
            }
        }

        for v in from where !adresBevat(m.from, v) { return false }
        for v in to where !adresBevat(m.to, v) { return false }
        for v in subject where !bevat(m.subject, v) { return false }
        for v in text {
            let inOnderwerp = bevat(m.subject, v)
            let inPreview = m.preview.map { bevat($0, v) } ?? false
            if !inOnderwerp && !inPreview && !adresBevat(m.from, v) { return false }
        }
        if hasAttachment && !m.hasAttachments { return false }
        // unread true → alleen ongelezen (!isSeen); false → alleen gelezen (isSeen).
        if let unread, unread == m.isSeen { return false }
        if let flagged, flagged != m.isFlagged { return false }
        if let before, m.date >= before { return false }
        if let since, m.date < since { return false }
        return true
    }
}
