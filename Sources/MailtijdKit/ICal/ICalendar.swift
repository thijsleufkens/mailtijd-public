import Foundation

/// Eén regel uit een iCalendar-bestand: NAAM;PARAM=waarde:WAARDE
public struct ICalProperty: Sendable, Equatable {
    public var name: String
    public var params: [String: String]
    public var value: String

    /// TEXT-waarde zonder escapes (\n \, \; \\).
    public var text: String { ICalText.unescape(value) }
}

/// Een component (VCALENDAR, VEVENT, VTIMEZONE, VALARM, ...).
public struct ICalComponent: Sendable, Equatable {
    public var name: String
    public var properties: [ICalProperty]
    public var components: [ICalComponent]

    public func first(_ name: String) -> ICalProperty? {
        properties.first { $0.name == name }
    }

    public func all(_ name: String) -> [ICalProperty] {
        properties.filter { $0.name == name }
    }

    /// Alle subcomponenten met deze naam, recursief.
    public func descendants(named n: String) -> [ICalComponent] {
        var out: [ICalComponent] = []
        for c in components {
            if c.name == n { out.append(c) }
            out.append(contentsOf: c.descendants(named: n))
        }
        return out
    }
}

public enum ICalText {
    public static func unescape(_ s: String) -> String {
        guard s.contains("\\") else { return s }
        var out = ""
        var it = s.makeIterator()
        while let c = it.next() {
            if c == "\\", let n = it.next() {
                switch n {
                case "n", "N": out.append("\n")
                default: out.append(n)
                }
            } else {
                out.append(c)
            }
        }
        return out
    }

    public static func escape(_ s: String) -> String {
        s.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: ";", with: "\\;")
            .replacingOccurrences(of: ",", with: "\\,")
            .replacingOccurrences(of: "\r\n", with: "\\n")
            .replacingOccurrences(of: "\n", with: "\\n")
    }
}

public enum ICalParser {
    /// Ontvouwen: een regel die met spatie of tab begint hoort bij de vorige.
    static func unfold(_ s: String) -> [String] {
        var lines: [String] = []
        for raw in s.split(omittingEmptySubsequences: true, whereSeparator: { $0 == "\n" || $0 == "\r\n" || $0 == "\r" }) {
            if (raw.first == " " || raw.first == "\t"), !lines.isEmpty {
                lines[lines.count - 1] += raw.dropFirst()
            } else {
                lines.append(String(raw))
            }
        }
        return lines
    }

    static func parseLine(_ line: String) -> ICalProperty? {
        // Naam en parameters lopen tot de eerste ':' buiten aanhalingstekens.
        var inQuote = false
        var colon: String.Index?
        for i in line.indices {
            let c = line[i]
            if c == "\"" { inQuote.toggle() }
            if c == ":" && !inQuote { colon = i; break }
        }
        guard let colon else { return nil }
        let head = line[..<colon]
        let value = String(line[line.index(after: colon)...])
        var parts: [String] = []
        var cur = ""
        inQuote = false
        for c in head {
            if c == "\"" { inQuote.toggle(); continue }
            if c == ";" && !inQuote { parts.append(cur); cur = ""; continue }
            cur.append(c)
        }
        parts.append(cur)
        guard let name = parts.first?.uppercased(), !name.isEmpty else { return nil }
        var params: [String: String] = [:]
        for p in parts.dropFirst() {
            guard let eq = p.firstIndex(of: "=") else { continue }
            params[p[..<eq].uppercased()] = String(p[p.index(after: eq)...])
        }
        return ICalProperty(name: name, params: params, value: value)
    }

    /// Parset een volledig iCalendar-document. Geeft de buitenste component (meestal VCALENDAR).
    public static func parse(_ text: String) -> ICalComponent? {
        var stack: [ICalComponent] = []
        var root: ICalComponent?
        for line in unfold(text) {
            guard let p = parseLine(line) else { continue }
            if p.name == "BEGIN" {
                stack.append(ICalComponent(name: p.value.uppercased().trimmingCharacters(in: .whitespaces), properties: [], components: []))
            } else if p.name == "END" {
                guard let done = stack.popLast() else { continue }
                if stack.isEmpty { root = done } else { stack[stack.count - 1].components.append(done) }
            } else if !stack.isEmpty {
                stack[stack.count - 1].properties.append(p)
            }
        }
        // Afgebroken bestand: neem wat we hebben
        while let done = stack.popLast() {
            if stack.isEmpty { root = done } else { stack[stack.count - 1].components.append(done) }
        }
        return root
    }
}

/// Tijdzones, inclusief de Windows-namen die Microsoft 365 in geïmporteerde afspraken zet.
public enum ICalTimeZone {
    static let windows: [String: String] = [
        "W. Europe Standard Time": "Europe/Amsterdam",
        "Romance Standard Time": "Europe/Paris",
        "Central Europe Standard Time": "Europe/Budapest",
        "Central European Standard Time": "Europe/Warsaw",
        "GMT Standard Time": "Europe/London",
        "Greenwich Standard Time": "Atlantic/Reykjavik",
        "UTC": "UTC",
        "Coordinated Universal Time": "UTC",
        "E. Europe Standard Time": "Europe/Chisinau",
        "FLE Standard Time": "Europe/Helsinki",
        "GTB Standard Time": "Europe/Bucharest",
        "Eastern Standard Time": "America/New_York",
        "Central Standard Time": "America/Chicago",
        "Mountain Standard Time": "America/Denver",
        "Pacific Standard Time": "America/Los_Angeles",
        "India Standard Time": "Asia/Kolkata",
        "China Standard Time": "Asia/Shanghai",
        "Tokyo Standard Time": "Asia/Tokyo",
        "AUS Eastern Standard Time": "Australia/Sydney",
        "Singapore Standard Time": "Asia/Singapore",
    ]

    /// Zoekt een TimeZone bij een TZID. Probeert IANA, dan Windows-namen, dan de
    /// "/mozilla.org/.../Europe/Amsterdam"-vorm, dan de offsets uit VTIMEZONE.
    public static func resolve(_ tzid: String?, vtimezones: [ICalComponent] = []) -> TimeZone? {
        guard var id = tzid?.trimmingCharacters(in: CharacterSet(charactersIn: "\" ")), !id.isEmpty else { return nil }
        if let tz = TimeZone(identifier: id) { return tz }
        if let mapped = windows[id], let tz = TimeZone(identifier: mapped) { return tz }
        // "(UTC+01:00) Amsterdam, Berlijn, ..." en varianten
        if id.contains("Amsterdam") || id.contains("Brussel") || id.contains("Berlin") { return TimeZone(identifier: "Europe/Amsterdam") }
        if let slash = id.range(of: "/", options: .backwards) {
            // /citadel.org/20190101_1/Europe/Amsterdam → probeer de laatste twee delen
            let comps = id.split(separator: "/")
            if comps.count >= 2, let tz = TimeZone(identifier: comps.suffix(2).joined(separator: "/")) { return tz }
            id = String(id[slash.upperBound...])
        }
        // Laatste redmiddel: de standaardoffset uit de VTIMEZONE
        if let vtz = vtimezones.first(where: { $0.first("TZID")?.value == tzid }),
           let std = vtz.components.first(where: { $0.name == "STANDARD" }),
           let off = std.first("TZOFFSETTO").flatMap({ parseOffset($0.value) }) {
            let dst = vtz.components.first(where: { $0.name == "DAYLIGHT" })?.first("TZOFFSETTO").flatMap { parseOffset($0.value) }
            if off == 3600 && dst == 7200 { return TimeZone(identifier: "Europe/Amsterdam") }
            if off == 0 && dst == 3600 { return TimeZone(identifier: "Europe/London") }
            return TimeZone(secondsFromGMT: off)
        }
        return nil
    }

    static func parseOffset(_ s: String) -> Int? {
        let t = s.trimmingCharacters(in: .whitespaces)
        guard t.count >= 5, let sign = t.first, sign == "+" || sign == "-" else { return nil }
        let digits = t.dropFirst()
        guard let h = Int(digits.prefix(2)), let m = Int(digits.dropFirst(2).prefix(2)) else { return nil }
        let sec = digits.count >= 6 ? Int(digits.dropFirst(4).prefix(2)) ?? 0 : 0
        return (sign == "-" ? -1 : 1) * (h * 3600 + m * 60 + sec)
    }
}

/// Een datum(-tijd) uit iCalendar met de informatie die nodig is om te herhalen.
public struct ICalDateTime: Sendable, Equatable, Hashable {
    public var date: Date
    public var isDateOnly: Bool
    /// nil = UTC of zwevend; zwevend wordt in de lokale zone gelezen.
    public var timeZone: TimeZone

    public static func parse(_ p: ICalProperty, vtimezones: [ICalComponent] = [], defaultZone: TimeZone = .current) -> ICalDateTime? {
        let v = p.value.trimmingCharacters(in: .whitespaces)
        let isDate = p.params["VALUE"]?.uppercased() == "DATE" || (v.count == 8 && !v.contains("T"))
        let tz: TimeZone
        if v.hasSuffix("Z") {
            tz = TimeZone(identifier: "UTC")!
        } else if let resolved = ICalTimeZone.resolve(p.params["TZID"], vtimezones: vtimezones) {
            tz = resolved
        } else {
            tz = defaultZone
        }
        guard let d = parseValue(v, isDate: isDate, timeZone: isDate ? defaultZone : tz) else { return nil }
        return ICalDateTime(date: d, isDateOnly: isDate, timeZone: isDate ? defaultZone : tz)
    }

    static func parseValue(_ v: String, isDate: Bool, timeZone: TimeZone) -> Date? {
        let digits = v.filter { $0.isNumber }
        guard digits.count >= 8, let y = Int(digits.prefix(4)), let mo = Int(digits.dropFirst(4).prefix(2)), let d = Int(digits.dropFirst(6).prefix(2)) else { return nil }
        var c = DateComponents(year: y, month: mo, day: d, hour: 0, minute: 0, second: 0)
        if !isDate {
            guard digits.count >= 14, let h = Int(digits.dropFirst(8).prefix(2)), let mi = Int(digits.dropFirst(10).prefix(2)), let s = Int(digits.dropFirst(12).prefix(2)) else { return nil }
            c.hour = h; c.minute = mi; c.second = min(s, 59)
        }
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        return cal.date(from: c)
    }

    /// ISO 8601-duur zoals P1D, PT1H30M, -PT15M, P2W.
    public static func parseDuration(_ s: String) -> TimeInterval? {
        var t = Substring(s.trimmingCharacters(in: .whitespaces).uppercased())
        var sign: Double = 1
        if t.first == "-" { sign = -1; t = t.dropFirst() } else if t.first == "+" { t = t.dropFirst() }
        guard t.first == "P" else { return nil }
        t = t.dropFirst()
        var total: Double = 0
        var num = ""
        var inTime = false
        for c in t {
            if c == "T" { inTime = true; continue }
            if c.isNumber { num.append(c); continue }
            guard let n = Double(num) else { return nil }
            num = ""
            switch (c, inTime) {
            case ("W", _): total += n * 7 * 86400
            case ("D", _): total += n * 86400
            case ("H", true): total += n * 3600
            case ("M", true): total += n * 60
            case ("S", true): total += n
            default: return nil
            }
        }
        return sign * total
    }
}

public struct Attendee: Sendable, Hashable, Codable {
    public enum Status: String, Sendable, Codable {
        case needsAction = "NEEDS-ACTION", accepted = "ACCEPTED", declined = "DECLINED", tentative = "TENTATIVE", delegated = "DELEGATED"
    }
    public var address: EmailAddress
    public var status: Status
    public var isOptional: Bool
}

/// Een afspraak (master of uitzondering) zoals hij in de agenda staat.
public struct CalendarEvent: Sendable, Hashable, Identifiable {
    public var uid: String
    public var recurrenceID: Date?
    public var summary: String
    public var location: String?
    public var notes: String?
    public var url: URL?
    public var start: Date
    public var end: Date
    public var isAllDay: Bool
    public var timeZone: TimeZone
    public var rrule: RecurrenceRule?
    public var exdates: Set<Date>
    public var rdates: [Date]
    public var status: String?
    public var transparency: String?
    public var organizer: EmailAddress?
    public var attendees: [Attendee]
    public var sequence: Int
    /// Video-link (Teams, Meet, Zoom, Jitsi) uit locatie, URL of beschrijving.
    public var conferenceURL: URL? {
        // Een https-URL in het URL-veld is altijd de vergaderlink (ook een eigen Jitsi-server).
        if let url, url.scheme == "https" { return url }
        return ConferenceLink.find(in: [location, notes])
    }

    public var id: String { uid + "|" + (recurrenceID.map { String($0.timeIntervalSince1970) } ?? "master") }
    public var isCancelled: Bool { status?.uppercased() == "CANCELLED" }
    public var duration: TimeInterval { end.timeIntervalSince(start) }

    public static func from(_ c: ICalComponent, vtimezones: [ICalComponent], defaultZone: TimeZone = .current) -> CalendarEvent? {
        guard c.name == "VEVENT", let uid = c.first("UID")?.value,
              let dtstartP = c.first("DTSTART"),
              let start = ICalDateTime.parse(dtstartP, vtimezones: vtimezones, defaultZone: defaultZone) else { return nil }
        var end: Date
        if let e = c.first("DTEND").flatMap({ ICalDateTime.parse($0, vtimezones: vtimezones, defaultZone: defaultZone) }) {
            end = e.date
        } else if let d = c.first("DURATION").flatMap({ ICalDateTime.parseDuration($0.value) }) {
            end = start.date.addingTimeInterval(d)
        } else {
            end = start.isDateOnly ? start.date.addingTimeInterval(86400) : start.date
        }
        if end < start.date { end = start.date }
        var exdates = Set<Date>()
        for p in c.all("EXDATE") {
            for piece in p.value.split(separator: ",") {
                var single = p
                single.value = String(piece)
                if let d = ICalDateTime.parse(single, vtimezones: vtimezones, defaultZone: defaultZone) { exdates.insert(d.date) }
            }
        }
        var rdates: [Date] = []
        for p in c.all("RDATE") where p.params["VALUE"]?.uppercased() != "PERIOD" {
            for piece in p.value.split(separator: ",") {
                var single = p
                single.value = String(piece)
                if let d = ICalDateTime.parse(single, vtimezones: vtimezones, defaultZone: defaultZone) { rdates.append(d.date) }
            }
        }
        let organizer = c.first("ORGANIZER").map { p in
            EmailAddress(name: p.params["CN"].map(ICalText.unescape), address: mailto(p.value))
        }
        let attendees = c.all("ATTENDEE").map { p in
            Attendee(
                address: EmailAddress(name: p.params["CN"].map(ICalText.unescape), address: mailto(p.value)),
                status: Attendee.Status(rawValue: (p.params["PARTSTAT"] ?? "NEEDS-ACTION").uppercased()) ?? .needsAction,
                isOptional: p.params["ROLE"]?.uppercased() == "OPT-PARTICIPANT"
            )
        }
        return CalendarEvent(
            uid: uid,
            recurrenceID: c.first("RECURRENCE-ID").flatMap { ICalDateTime.parse($0, vtimezones: vtimezones, defaultZone: defaultZone)?.date },
            summary: c.first("SUMMARY")?.text ?? "",
            location: c.first("LOCATION")?.text.nilIfEmpty,
            notes: c.first("DESCRIPTION")?.text.nilIfEmpty,
            url: c.first("URL").flatMap { URL(string: $0.value.trimmingCharacters(in: .whitespaces)) },
            start: start.date,
            end: end,
            isAllDay: start.isDateOnly,
            timeZone: start.timeZone,
            rrule: c.first("RRULE").flatMap { RecurrenceRule.parse($0.value, timeZone: start.timeZone, vtimezones: vtimezones) },
            exdates: exdates,
            rdates: rdates,
            status: c.first("STATUS")?.value,
            transparency: c.first("TRANSP")?.value,
            organizer: organizer,
            attendees: attendees,
            sequence: c.first("SEQUENCE").flatMap { Int($0.value) } ?? 0
        )
    }

    static func mailto(_ v: String) -> String {
        let t = v.trimmingCharacters(in: .whitespaces)
        if t.lowercased().hasPrefix("mailto:") { return String(t.dropFirst(7)) }
        return t
    }
}

extension String {
    var nilIfEmpty: String? {
        let t = trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? nil : self
    }
}

public enum ConferenceLink {
    static let hosts = ["teams.microsoft.com", "teams.live.com", "meet.google.com", "zoom.us", "meet.jit.si", "whereby.com", "webex.com", "/call/"]

    public static func find(in texts: [String?]) -> URL? {
        for t in texts.compactMap({ $0 }) {
            guard let detector = try? NSRegularExpression(pattern: "https://[^\\s<>\"]+", options: []) else { return nil }
            let ns = t as NSString
            for m in detector.matches(in: t, range: NSRange(location: 0, length: ns.length)) {
                let s = ns.substring(with: m.range)
                if hosts.contains(where: { s.contains($0) }), let url = URL(string: s) { return url }
            }
        }
        return nil
    }
}

/// Eén voorkomen van een (herhalende) afspraak.
public struct EventOccurrence: Sendable, Hashable, Identifiable {
    public var event: CalendarEvent
    public var start: Date
    public var end: Date
    /// Starttijd volgens de herhalingsregel (= RECURRENCE-ID), nodig om één voorkomen te wijzigen.
    public var originalStart: Date
    public var calendarID: String

    public var id: String { calendarID + "|" + event.uid + "|" + String(originalStart.timeIntervalSince1970) }
}
