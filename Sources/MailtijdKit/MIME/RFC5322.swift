import Foundation

// TAAK VOOR WORKER: implementeer de functies hieronder. Signaturen niet wijzigen.
// EmailAddress staat in Sources/LoketKit/Model/Mail.swift (init(name:address:) maakt
// lege/witruimte-namen zelf nil).

public enum AddressParser {
    /// Parset een RFC 5322 adreslijst zoals in een From/To/Cc-header (al ontvouwd, al
    /// RFC 2047-gedecodeerd). Ondersteunt:
    /// - kale adressen: `jan@voorbeeld.nl`
    /// - naam + hoekhaken: `Jan Jansen <jan@voorbeeld.nl>` en `"Jansen, Jan" <jan@voorbeeld.nl>`
    ///   (komma binnen aanhalingstekens splitst niet; `\"` binnen aanhalingstekens is een ")
    /// - commentaar tussen haakjes wordt genegeerd, maar als er géén naam is en wel een
    ///   commentaar ná een kaal adres (`jan@voorbeeld.nl (Jan Jansen)`), wordt het commentaar de naam
    /// - groepen: `Team: a@x.nl, b@x.nl;` geeft de leden (groepsnaam vervalt); `undisclosed-recipients:;` geeft niets
    /// - lege elementen (`a@x.nl,,b@x.nl`) en witruimte worden overgeslagen
    /// - adressen worden getrimd; hoofdletters blijven zoals ze zijn
    /// Elementen zonder "@" worden overgeslagen.
    public static func parseList(_ header: String) -> [EmailAddress] {
        var result: [EmailAddress] = []

        var phrase = ""            // naam-tekst buiten haken
        var angle: String? = nil   // inhoud van <...>
        var inAngle = false
        var inQuote = false
        var escaped = false
        var commentDepth = 0
        var comment = ""
        var commentName: String? = nil  // commentaar ná een kaal adres

        func flush() {
            defer {
                phrase = ""
                angle = nil
                inAngle = false
                inQuote = false
                escaped = false
                comment = ""
                commentName = nil
            }
            let address: String
            let name: String?
            if let a = angle {
                address = a.trimmingCharacters(in: .whitespaces)
                name = phrase
            } else {
                address = phrase.trimmingCharacters(in: .whitespaces)
                name = commentName
            }
            guard address.contains("@") else { return }
            result.append(EmailAddress(name: name, address: address))
        }

        for ch in header {
            if inQuote {
                if escaped {
                    phrase.append(ch)
                    escaped = false
                } else if ch == "\\" {
                    escaped = true
                } else if ch == "\"" {
                    inQuote = false
                } else {
                    phrase.append(ch)
                }
                continue
            }
            if commentDepth > 0 {
                if ch == "(" {
                    commentDepth += 1
                    comment.append(ch)
                } else if ch == ")" {
                    commentDepth -= 1
                    if commentDepth == 0 {
                        // Commentaar ná een kaal adres (zonder hoekhaken) wordt de naam.
                        if angle == nil && phrase.contains("@") && !inAngle {
                            commentName = comment
                        }
                        comment = ""
                    } else {
                        comment.append(ch)
                    }
                } else {
                    comment.append(ch)
                }
                continue
            }
            switch ch {
            case "\"":
                if !inAngle { inQuote = true }
            case "(":
                commentDepth = 1
                comment = ""
            case "<":
                if !inAngle {
                    inAngle = true
                    angle = ""
                }
            case ">":
                inAngle = false
            case ":", ";", ",":
                if ch == ":" {
                    // Group: de tekst vóór de dubbele punt is de groepsnaam, die vervalt.
                    phrase = ""
                } else {
                    flush()
                }
            default:
                if inAngle {
                    angle?.append(ch)
                } else {
                    phrase.append(ch)
                }
            }
        }
        flush()
        return result
    }
}

public enum MailDate {
    private static let monthNames = [
        "jan", "feb", "mar", "apr", "may", "jun",
        "jul", "aug", "sep", "oct", "nov", "dec",
    ]
    private static let dayNames = ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"]
    private static let monthDays = [31, 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31]

    private static let zoneOffsets: [String: Int] = [
        "GMT": 0, "UT": 0, "UTC": 0,
        "EST": -5 * 3600, "EDT": -4 * 3600,
        "CST": -6 * 3600, "CDT": -5 * 3600,
        "MST": -7 * 3600, "MDT": -6 * 3600,
        "PST": -8 * 3600, "PDT": -7 * 3600,
    ]

    /// RFC 5322-datum, tolerant: `Tue, 3 Dec 2026 10:05:00 +0100`, zonder dag-van-de-week,
    /// zonder seconden (`3 Dec 2026 10:05 +0100`), met commentaar erachter (`... +0000 (UTC)`),
    /// met verouderde zones `GMT`, `UT`, `UTC`, `EST`(-5), `EDT`(-4), `CST`(-6), `CDT`(-5),
    /// `MST`(-7), `MDT`(-6), `PST`(-8), `PDT`(-7), en tweecijferige jaren (<50 → 20xx, anders 19xx).
    /// Maandnamen hoofdletterongevoelig. Ontbreekt de zone: UTC. Ongeldig: nil.
    public static func parse(_ s: String) -> Date? {
        var tokens = stripComments(s)
            .split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "\r" || $0 == "\n" })
            .map(String.init)
        // Dag-van-de-week weglaten: `Tue,` (of `Tuesday,`) als eerste token.
        if let first = tokens.first, first.hasSuffix(",") {
            tokens.removeFirst()
        }
        guard tokens.count >= 4 else { return nil }
        guard let day = Int(tokens[0]), (1...31).contains(day) else { return nil }
        guard let month = monthNames.firstIndex(of: tokens[1].lowercased()) else { return nil }
        return buildDate(day: day, month: month + 1, yearToken: tokens[2], rest: Array(tokens[3...]))
    }

    /// IMAP INTERNALDATE: `17-Jul-1996 02:44:25 -0700` (dag mag met spatie beginnen: ` 7-Jul-1996 ...`).
    public static func parseInternalDate(_ s: String) -> Date? {
        let trimmed = s.trimmingCharacters(in: .whitespaces)
        let parts = trimmed.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: true)
        guard parts.count == 2 else { return nil }
        let dateParts = parts[0].split(separator: "-")
        guard dateParts.count == 3,
              let day = Int(dateParts[0]), (1...31).contains(day),
              let month = monthNames.firstIndex(of: dateParts[1].prefix(3).lowercased())
        else { return nil }
        let rest = parts[1].split(separator: " ").map(String.init)
        return buildDate(day: day, month: month + 1, yearToken: String(dateParts[2]), rest: rest)
    }

    /// Opmaak voor een uitgaande Date-header, altijd Engels, met de gegeven tijdzone:
    /// `Sat, 19 Dec 2026 14:03:09 +0100`. Dag zonder voorloopnul.
    public static func format(_ date: Date, timeZone: TimeZone = .current) -> String {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        let c = cal.dateComponents([.year, .month, .day, .hour, .minute, .second, .weekday], from: date)
        guard let weekday = c.weekday, let year = c.year, let month = c.month,
              let day = c.day, let hour = c.hour, let minute = c.minute, let second = c.second
        else { return "" }
        let dayName = dayNames[(weekday + 6) % 7]
        let monthName = monthNames[month - 1].prefix(1).uppercased() + monthNames[month - 1].dropFirst()
        let offset = timeZone.secondsFromGMT(for: date)
        let sign = offset < 0 ? "-" : "+"
        let a = abs(offset)
        return "\(dayName), \(day) \(monthName) \(year) "
            + String(format: "%02d:%02d:%02d", hour, minute, second)
            + " \(sign)\(String(format: "%02d%02d", a / 3600, (a % 3600) / 60))"
    }

    // MARK: - Hulpfuncties

    /// Haalt commentaar-takjes `( ... )` (netjes genest) weg.
    private static func stripComments(_ s: String) -> String {
        var out = ""
        var depth = 0
        for ch in s {
            if ch == "(" {
                depth += 1
            } else if ch == ")" {
                if depth > 0 { depth -= 1 }
            } else if depth == 0 {
                out.append(ch)
            }
        }
        return out
    }

    /// Bouwt de Date uit dag, maand, jaartoken en de resterende tokens (`tijd [zone]`).
    private static func buildDate(day: Int, month: Int, yearToken: String, rest: [String]) -> Date? {
        guard let y = Int(yearToken), yearToken.count >= 1 else { return nil }
        let year: Int
        if yearToken.count <= 2 {
            year = y < 50 ? 2000 + y : 1900 + y
        } else {
            year = y
        }
        guard let timeToken = rest.first else { return nil }
        let timeParts = timeToken.split(separator: ":", omittingEmptySubsequences: false)
        guard timeParts.count == 2 || timeParts.count == 3,
              let hour = Int(timeParts[0]), (0...23).contains(hour),
              let minute = Int(timeParts[1]), (0...59).contains(minute)
        else { return nil }
        var second = 0
        if timeParts.count == 3 {
            guard let v = Int(timeParts[2]), (0...59).contains(v) else { return nil }
            second = v
        }
        var offsetSeconds = 0
        if rest.count >= 2 {
            let z = rest[1]
            if z.hasPrefix("+") || z.hasPrefix("-") {
                let digits = z.dropFirst()
                guard digits.count == 4, digits.allSatisfy({ $0.isNumber }),
                      let oh = Int(digits.prefix(2)), let om = Int(digits.suffix(2)),
                      oh <= 23, om <= 59
                else { return nil }
                offsetSeconds = (oh * 3600 + om * 60) * (z.hasPrefix("-") ? -1 : 1)
            } else if let named = zoneOffsets[z.uppercased()] {
                offsetSeconds = named
            } else {
                return nil
            }
        }
        // Maanddag-limiet (ook schrikkeljaar).
        let isLeap = (year % 4 == 0 && year % 100 != 0) || year % 400 == 0
        let maxDay = month == 2 && isLeap ? 29 : monthDays[month - 1]
        guard day <= maxDay else { return nil }

        var comp = DateComponents()
        comp.year = year
        comp.month = month
        comp.day = day
        comp.hour = hour
        comp.minute = minute
        comp.second = second
        comp.timeZone = TimeZone(identifier: "UTC")
        guard let local = Calendar(identifier: .gregorian).date(from: comp) else { return nil }
        // Lokale tijd = UTC + offset, dus UTC = lokaal - offset.
        return local.addingTimeInterval(TimeInterval(-offsetSeconds))
    }
}