import Foundation

/// Wat de gebruiker in de afspraak-editor invult.
public struct EventDraft: Sendable, Equatable {
    public var summary: String
    public var location: String?
    public var notes: String?
    public var start: Date
    public var end: Date
    public var isAllDay: Bool
    public var timeZone: TimeZone
    /// Eenvoudige herhaling zoals de editor die aanbiedt, bv. "FREQ=WEEKLY" of nil.
    public var rrule: String?
    /// Minuten vóór de start voor een melding, of nil.
    public var alarmMinutesBefore: Int?
    /// Genodigden. nil = bestaande deelnemers ongemoeid laten (bij wijzigen).
    public var attendees: [EmailAddress]?
    /// Jij, als organisator; verplicht zodra er genodigden zijn.
    public var organizer: EmailAddress?
    /// Vergaderlink (Talk, Jitsi, Teams…), als URL-veld in de afspraak.
    public var meetingURL: String?

    public init(summary: String, location: String? = nil, notes: String? = nil, start: Date, end: Date, isAllDay: Bool = false, timeZone: TimeZone = .current, rrule: String? = nil, alarmMinutesBefore: Int? = nil, attendees: [EmailAddress]? = nil, organizer: EmailAddress? = nil, meetingURL: String? = nil) {
        self.summary = summary
        self.location = location
        self.notes = notes
        self.start = start
        self.end = end
        self.isAllDay = isAllDay
        self.timeZone = timeZone
        self.rrule = rrule
        self.alarmMinutesBefore = alarmMinutesBefore
        self.attendees = attendees
        self.organizer = organizer
        self.meetingURL = meetingURL
    }
}

public enum ICalWriter {
    // MARK: - Serialiseren

    /// Vouwt regels op 75 octets zonder een UTF-8-teken te splitsen.
    public static func fold(_ line: String) -> String {
        var out = ""
        var count = 0
        for ch in line {
            let n = String(ch).utf8.count
            if count + n > 75 {
                out += "\r\n "
                count = 1
            }
            out.append(ch)
            count += n
        }
        return out
    }

    static func serialize(_ p: ICalProperty) -> String {
        var head = p.name
        for (k, v) in p.params.sorted(by: { $0.key < $1.key }) {
            let needsQuote = v.contains(where: { $0 == ":" || $0 == ";" || $0 == "," })
            head += ";\(k)=" + (needsQuote ? "\"\(v)\"" : v)
        }
        return fold(head + ":" + p.value)
    }

    public static func serialize(_ c: ICalComponent) -> String {
        var lines = ["BEGIN:\(c.name)"]
        lines += c.properties.map(serialize)
        lines += c.components.map(serialize)
        lines.append("END:\(c.name)")
        return lines.joined(separator: "\r\n")
    }

    // MARK: - Datums

    static func stamp(_ d: Date, in tz: TimeZone, utc: Bool) -> String {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = utc ? TimeZone(identifier: "UTC")! : tz
        let c = cal.dateComponents([.year, .month, .day, .hour, .minute, .second], from: d)
        return String(format: "%04d%02d%02dT%02d%02d%02d", c.year!, c.month!, c.day!, c.hour!, c.minute!, c.second!) + (utc ? "Z" : "")
    }

    static func dateOnly(_ d: Date, in tz: TimeZone) -> String {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = tz
        let c = cal.dateComponents([.year, .month, .day], from: d)
        return String(format: "%04d%02d%02d", c.year!, c.month!, c.day!)
    }

    static func dateProps(_ draft: EventDraft) -> [ICalProperty] {
        if draft.isAllDay {
            var cal = Calendar(identifier: .gregorian)
            cal.timeZone = draft.timeZone
            let startDay = cal.startOfDay(for: draft.start)
            var endDay = cal.startOfDay(for: draft.end)
            if endDay <= startDay { endDay = cal.date(byAdding: .day, value: 1, to: startDay)! }
            return [
                ICalProperty(name: "DTSTART", params: ["VALUE": "DATE"], value: dateOnly(startDay, in: draft.timeZone)),
                ICalProperty(name: "DTEND", params: ["VALUE": "DATE"], value: dateOnly(endDay, in: draft.timeZone)),
            ]
        }
        if draft.rrule == nil || draft.timeZone.identifier == "UTC" {
            return [
                ICalProperty(name: "DTSTART", params: [:], value: stamp(draft.start, in: draft.timeZone, utc: true)),
                ICalProperty(name: "DTEND", params: [:], value: stamp(draft.end, in: draft.timeZone, utc: true)),
            ]
        }
        // Herhalend: lokale tijd met TZID, anders verschuift de afspraak bij zomertijd
        let tzid = draft.timeZone.identifier
        return [
            ICalProperty(name: "DTSTART", params: ["TZID": tzid], value: stamp(draft.start, in: draft.timeZone, utc: false)),
            ICalProperty(name: "DTEND", params: ["TZID": tzid], value: stamp(draft.end, in: draft.timeZone, utc: false)),
        ]
    }

    /// VTIMEZONE voor een zone. Europese zones met zomertijd krijgen de EU-regel;
    /// andere zones een vaste offset (goed genoeg voor wat de editor aanmaakt).
    static func vtimezone(_ tz: TimeZone, around date: Date) -> ICalComponent {
        func offset(_ s: Int) -> String {
            let sign = s < 0 ? "-" : "+"
            let a = abs(s)
            return String(format: "%@%02d%02d", sign, a / 3600, (a % 3600) / 60)
        }
        var comps: [ICalComponent] = []
        let std = tz.secondsFromGMT(for: date) - Int(tz.daylightSavingTimeOffset(for: date))
        let observesDST = tz.nextDaylightSavingTimeTransition(after: date) != nil
        if observesDST && tz.identifier.hasPrefix("Europe/") {
            let dst = std + 3600
            comps.append(ICalComponent(name: "DAYLIGHT", properties: [
                ICalProperty(name: "TZOFFSETFROM", params: [:], value: offset(std)),
                ICalProperty(name: "TZOFFSETTO", params: [:], value: offset(dst)),
                ICalProperty(name: "DTSTART", params: [:], value: "19810329T020000"),
                ICalProperty(name: "RRULE", params: [:], value: "FREQ=YEARLY;BYMONTH=3;BYDAY=-1SU"),
            ], components: []))
            comps.append(ICalComponent(name: "STANDARD", properties: [
                ICalProperty(name: "TZOFFSETFROM", params: [:], value: offset(dst)),
                ICalProperty(name: "TZOFFSETTO", params: [:], value: offset(std)),
                ICalProperty(name: "DTSTART", params: [:], value: "19961027T030000"),
                ICalProperty(name: "RRULE", params: [:], value: "FREQ=YEARLY;BYMONTH=10;BYDAY=-1SU"),
            ], components: []))
        } else {
            comps.append(ICalComponent(name: "STANDARD", properties: [
                ICalProperty(name: "TZOFFSETFROM", params: [:], value: offset(std)),
                ICalProperty(name: "TZOFFSETTO", params: [:], value: offset(std)),
                ICalProperty(name: "DTSTART", params: [:], value: "19700101T000000"),
            ], components: []))
        }
        return ICalComponent(name: "VTIMEZONE", properties: [ICalProperty(name: "TZID", params: [:], value: tz.identifier)], components: comps)
    }

    static func alarm(_ minutes: Int) -> ICalComponent {
        ICalComponent(name: "VALARM", properties: [
            ICalProperty(name: "ACTION", params: [:], value: "DISPLAY"),
            ICalProperty(name: "DESCRIPTION", params: [:], value: "Herinnering"),
            ICalProperty(name: "TRIGGER", params: [:], value: "-PT\(max(0, minutes))M"),
        ], components: [])
    }

    // MARK: - Deelnemers

    static func organizerProp(_ a: EmailAddress) -> ICalProperty {
        var params: [String: String] = [:]
        if let n = a.name?.nilIfEmpty { params["CN"] = n }
        return ICalProperty(name: "ORGANIZER", params: params, value: "mailto:" + a.address)
    }

    static func attendeeProp(_ a: EmailAddress, keeping old: ICalProperty? = nil) -> ICalProperty {
        var params = old?.params ?? ["ROLE": "REQ-PARTICIPANT", "PARTSTAT": "NEEDS-ACTION", "RSVP": "TRUE", "CUTYPE": "INDIVIDUAL"]
        if let n = a.name?.nilIfEmpty { params["CN"] = n }
        return ICalProperty(name: "ATTENDEE", params: params, value: "mailto:" + a.address)
    }

    /// Zet organisator, genodigden en vergaderlink volgens de draft. Bestaande genodigden
    /// houden hun antwoord (PARTSTAT); wie uit de lijst is gehaald verdwijnt.
    static func applyPeople(_ draft: EventDraft, to ev: inout ICalComponent) {
        if let url = draft.meetingURL {
            ev.properties.removeAll { $0.name == "URL" }
            if !url.isEmpty { ev.properties.append(ICalProperty(name: "URL", params: [:], value: url)) }
        }
        guard let attendees = draft.attendees else { return }
        let old = ev.properties.filter { $0.name == "ATTENDEE" }
        ev.properties.removeAll { $0.name == "ATTENDEE" }
        let organizer = draft.organizer
        if attendees.isEmpty {
            // Geen genodigden meer: dan ook geen organisator (anders blijft het een vergadering).
            if old.isEmpty == false || organizer != nil { ev.properties.removeAll { $0.name == "ORGANIZER" } }
            return
        }
        if let organizer, ev.first("ORGANIZER") == nil {
            ev.properties.append(organizerProp(organizer))
        }
        var seen = Set<String>()
        if let organizer {
            // De organisator staat ook als deelnemer (geaccepteerd), zoals Outlook en Nextcloud doen.
            let key = organizer.address.lowercased()
            seen.insert(key)
            let prev = old.first { CalendarEvent.mailto($0.value).lowercased() == key }
            var p = attendeeProp(organizer, keeping: prev)
            if prev == nil { p.params = ["ROLE": "CHAIR", "PARTSTAT": "ACCEPTED", "CUTYPE": "INDIVIDUAL"].merging(organizer.name.map { ["CN": $0] } ?? [:]) { $1 } }
            ev.properties.append(p)
        }
        for a in attendees {
            let key = a.address.lowercased()
            guard !seen.contains(key) else { continue }
            seen.insert(key)
            let prev = old.first { CalendarEvent.mailto($0.value).lowercased() == key }
            ev.properties.append(attendeeProp(a, keeping: prev))
        }
    }

    // MARK: - Nieuw

    public static func newEvent(_ draft: EventDraft, uid: String = UUID().uuidString, now: Date = Date()) -> String {
        var props: [ICalProperty] = [
            ICalProperty(name: "UID", params: [:], value: uid),
            ICalProperty(name: "DTSTAMP", params: [:], value: stamp(now, in: .current, utc: true)),
            ICalProperty(name: "CREATED", params: [:], value: stamp(now, in: .current, utc: true)),
            ICalProperty(name: "SUMMARY", params: [:], value: ICalText.escape(draft.summary)),
        ]
        props += dateProps(draft)
        if let l = draft.location?.nilIfEmpty { props.append(ICalProperty(name: "LOCATION", params: [:], value: ICalText.escape(l))) }
        if let n = draft.notes?.nilIfEmpty { props.append(ICalProperty(name: "DESCRIPTION", params: [:], value: ICalText.escape(n))) }
        if let r = draft.rrule { props.append(ICalProperty(name: "RRULE", params: [:], value: r)) }
        var event = ICalComponent(name: "VEVENT", properties: props, components: draft.alarmMinutesBefore.map { [alarm($0)] } ?? [])
        applyPeople(draft, to: &event)
        var cal = ICalComponent(name: "VCALENDAR", properties: [
            ICalProperty(name: "VERSION", params: [:], value: "2.0"),
            ICalProperty(name: "PRODID", params: [:], value: "-//Mailtijd//NL"),
            ICalProperty(name: "CALSCALE", params: [:], value: "GREGORIAN"),
        ], components: [])
        if draft.rrule != nil && !draft.isAllDay && draft.timeZone.identifier != "UTC" {
            cal.components.append(vtimezone(draft.timeZone, around: draft.start))
        }
        cal.components.append(event)
        return serialize(cal) + "\r\n"
    }

    // MARK: - Wijzigen

    /// Past de master-VEVENT in een bestaand bestand aan en laat de rest (deelnemers,
    /// alarmen, uitzonderingen, onbekende velden) staan. SEQUENCE gaat één omhoog.
    public static func update(ics: String, with draft: EventDraft, now: Date = Date()) -> String? {
        guard var cal = ICalParser.parse(ics), cal.name == "VCALENDAR",
              let idx = cal.components.firstIndex(where: { $0.name == "VEVENT" && $0.first("RECURRENCE-ID") == nil })
        else { return nil }
        var ev = cal.components[idx]
        let replaced: Set<String> = ["SUMMARY", "LOCATION", "DESCRIPTION", "DTSTART", "DTEND", "DURATION", "DTSTAMP", "LAST-MODIFIED", "SEQUENCE"]
        let seq = (ev.first("SEQUENCE").flatMap { Int($0.value) } ?? 0) + 1
        ev.properties.removeAll { replaced.contains($0.name) }
        if draft.rrule != nil || ev.first("RRULE") != nil {
            ev.properties.removeAll { $0.name == "RRULE" }
            if let r = draft.rrule { ev.properties.append(ICalProperty(name: "RRULE", params: [:], value: r)) }
        }
        ev.properties.append(ICalProperty(name: "SUMMARY", params: [:], value: ICalText.escape(draft.summary)))
        if let l = draft.location?.nilIfEmpty { ev.properties.append(ICalProperty(name: "LOCATION", params: [:], value: ICalText.escape(l))) }
        if let n = draft.notes?.nilIfEmpty { ev.properties.append(ICalProperty(name: "DESCRIPTION", params: [:], value: ICalText.escape(n))) }
        ev.properties += dateProps(draft)
        ev.properties.append(ICalProperty(name: "DTSTAMP", params: [:], value: stamp(now, in: .current, utc: true)))
        ev.properties.append(ICalProperty(name: "LAST-MODIFIED", params: [:], value: stamp(now, in: .current, utc: true)))
        ev.properties.append(ICalProperty(name: "SEQUENCE", params: [:], value: String(seq)))
        applyPeople(draft, to: &ev)
        cal.components[idx] = ev
        if draft.rrule != nil && !draft.isAllDay,
           !cal.components.contains(where: { $0.name == "VTIMEZONE" && $0.first("TZID")?.value == draft.timeZone.identifier }) {
            cal.components.insert(vtimezone(draft.timeZone, around: draft.start), at: 0)
        }
        return serialize(cal) + "\r\n"
    }

    /// Antwoord op een uitnodiging in je eigen agendakopie: zet je PARTSTAT.
    public static func setParticipation(ics: String, attendee email: String, status: Attendee.Status, now: Date = Date()) -> String? {
        guard var cal = ICalParser.parse(ics) else { return nil }
        var changed = false
        for i in cal.components.indices where cal.components[i].name == "VEVENT" {
            for j in cal.components[i].properties.indices {
                let p = cal.components[i].properties[j]
                guard p.name == "ATTENDEE", CalendarEvent.mailto(p.value).caseInsensitiveCompare(email) == .orderedSame else { continue }
                cal.components[i].properties[j].params["PARTSTAT"] = status.rawValue
                cal.components[i].properties[j].params.removeValue(forKey: "RSVP")
                changed = true
            }
        }
        return changed ? serialize(cal) + "\r\n" : nil
    }

    /// Eén voorkomen van een herhalende afspraak verwijderen: EXDATE toevoegen aan de master.
    public static func excludeOccurrence(ics: String, originalStart: Date) -> String? {
        guard var cal = ICalParser.parse(ics),
              let idx = cal.components.firstIndex(where: { $0.name == "VEVENT" && $0.first("RECURRENCE-ID") == nil }),
              let dtstart = cal.components[idx].first("DTSTART") else { return nil }
        let p: ICalProperty
        if dtstart.params["VALUE"] == "DATE" || dtstart.value.count == 8 {
            p = ICalProperty(name: "EXDATE", params: ["VALUE": "DATE"], value: dateOnly(originalStart, in: .current))
        } else if let tzid = dtstart.params["TZID"], let tz = ICalTimeZone.resolve(tzid, vtimezones: cal.descendants(named: "VTIMEZONE")) {
            p = ICalProperty(name: "EXDATE", params: ["TZID": tzid], value: stamp(originalStart, in: tz, utc: false))
        } else {
            p = ICalProperty(name: "EXDATE", params: [:], value: stamp(originalStart, in: .current, utc: true))
        }
        cal.components[idx].properties.append(p)
        // Een eventuele uitzondering voor dat voorkomen ook weghalen
        let tzs = cal.descendants(named: "VTIMEZONE")
        cal.components.removeAll { c in
            guard c.name == "VEVENT", let rid = c.first("RECURRENCE-ID"),
                  let d = ICalDateTime.parse(rid, vtimezones: tzs) else { return false }
            return d.date == originalStart
        }
        return serialize(cal) + "\r\n"
    }
}

extension ICalWriter {
    /// iMIP-uitnodiging (RFC 6047) of -afzegging: het agenda-object met METHOD erbij.
    /// Voor als de server zelf geen uitnodigingen mailt.
    public static func scheduling(ics: String, method: String) -> String? {
        guard var cal = ICalParser.parse(ics), cal.name == "VCALENDAR" else { return nil }
        cal.properties.removeAll { $0.name == "METHOD" }
        cal.properties.append(ICalProperty(name: "METHOD", params: [:], value: method))
        if method == "CANCEL" {
            for i in cal.components.indices where cal.components[i].name == "VEVENT" {
                cal.components[i].properties.removeAll { $0.name == "STATUS" }
                cal.components[i].properties.append(ICalProperty(name: "STATUS", params: [:], value: "CANCELLED"))
                let seq = (cal.components[i].first("SEQUENCE").flatMap { Int($0.value) } ?? 0) + 1
                cal.components[i].properties.removeAll { $0.name == "SEQUENCE" }
                cal.components[i].properties.append(ICalProperty(name: "SEQUENCE", params: [:], value: String(seq)))
            }
        }
        return serialize(cal) + "\r\n"
    }

    /// Heeft de server de genodigden zelf een uitnodiging gestuurd? Nextcloud/Sabre zet dan
    /// SCHEDULE-STATUS (bv. 1.1 = afgeleverd) op elke ATTENDEE.
    public static func serverScheduled(ics: String) -> Bool {
        guard let cal = ICalParser.parse(ics) else { return false }
        let attendees = cal.descendants(named: "VEVENT").flatMap { $0.properties.filter { $0.name == "ATTENDEE" } }
        return attendees.contains { ($0.params["SCHEDULE-STATUS"] ?? "").hasPrefix("1.") }
    }

    /// iMIP-antwoord (RFC 6047) op een uitnodiging: METHOD:REPLY met alleen jouw ATTENDEE-regel.
    public static func reply(to inviteICS: String, attendee email: String, name: String?, status: Attendee.Status, comment: String? = nil, now: Date = Date()) -> String? {
        guard let root = ICalParser.parse(inviteICS),
              let ev = root.descendants(named: "VEVENT").first,
              let uid = ev.first("UID") else { return nil }
        var props: [ICalProperty] = [uid]
        props.append(ICalProperty(name: "DTSTAMP", params: [:], value: stamp(now, in: .current, utc: true)))
        for name in ["RECURRENCE-ID", "SEQUENCE", "ORGANIZER", "DTSTART", "DTEND", "SUMMARY"] {
            if let p = ev.first(name) { props.append(p) }
        }
        var params = ["PARTSTAT": status.rawValue]
        if let name, !name.isEmpty { params["CN"] = name }
        props.append(ICalProperty(name: "ATTENDEE", params: params, value: "mailto:" + email))
        if let comment, !comment.isEmpty { props.append(ICalProperty(name: "COMMENT", params: [:], value: ICalText.escape(comment))) }
        let tzs = root.components.filter { $0.name == "VTIMEZONE" }
        let cal = ICalComponent(name: "VCALENDAR", properties: [
            ICalProperty(name: "VERSION", params: [:], value: "2.0"),
            ICalProperty(name: "PRODID", params: [:], value: "-//Mailtijd//NL"),
            ICalProperty(name: "METHOD", params: [:], value: "REPLY"),
        ], components: tzs + [ICalComponent(name: "VEVENT", properties: props, components: [])])
        return serialize(cal) + "\r\n"
    }
}

extension ICalWriter {
    /// iMIP-tegenvoorstel (RFC 5546 COUNTER): een ander tijdstip voorstellen aan de organisator.
    /// Outlook en Exchange tonen dit als "nieuw tijdstip voorgesteld"; andere agenda's lezen de mail.
    public static func counter(to inviteICS: String, attendee email: String, name: String?, start: Date, end: Date, comment: String?, now: Date = Date()) -> String? {
        guard let root = ICalParser.parse(inviteICS),
              let ev = root.descendants(named: "VEVENT").first,
              let uid = ev.first("UID") else { return nil }
        var props: [ICalProperty] = [uid]
        props.append(ICalProperty(name: "DTSTAMP", params: [:], value: stamp(now, in: .current, utc: true)))
        for name in ["RECURRENCE-ID", "SEQUENCE", "ORGANIZER", "SUMMARY", "LOCATION"] {
            if let p = ev.first(name) { props.append(p) }
        }
        props.append(ICalProperty(name: "DTSTART", params: [:], value: stamp(start, in: .current, utc: true)))
        props.append(ICalProperty(name: "DTEND", params: [:], value: stamp(end, in: .current, utc: true)))
        var params = ["PARTSTAT": "TENTATIVE"]
        if let name, !name.isEmpty { params["CN"] = name }
        props.append(ICalProperty(name: "ATTENDEE", params: params, value: "mailto:" + email))
        if let comment, !comment.isEmpty { props.append(ICalProperty(name: "COMMENT", params: [:], value: comment)) }
        let cal = ICalComponent(name: "VCALENDAR", properties: [
            ICalProperty(name: "VERSION", params: [:], value: "2.0"),
            ICalProperty(name: "PRODID", params: [:], value: "-//Mailtijd//NL"),
            ICalProperty(name: "METHOD", params: [:], value: "COUNTER"),
        ], components: [ICalComponent(name: "VEVENT", properties: props, components: [])])
        return serialize(cal) + "\r\n"
    }
}

extension ICalWriter {
    /// Organisator en deelnemers terugzetten in een afspraak die ze kwijt is (bv. na een
    /// export uit Exchange). Met `clientScheduled` krijgen ze SCHEDULE-AGENT=CLIENT: de server
    /// mailt dan niemand over deze wijziging.
    public static func restorePeople(ics: String, organizer: EmailAddress, attendees: [(address: EmailAddress, status: Attendee.Status)], clientScheduled: Bool = true) -> String? {
        guard var cal = ICalParser.parse(ics), cal.name == "VCALENDAR" else { return nil }
        func params(_ a: EmailAddress) -> [String: String] {
            var p: [String: String] = [:]
            if let n = a.name, !n.isEmpty { p["CN"] = n }
            if clientScheduled { p["SCHEDULE-AGENT"] = "CLIENT" }
            return p
        }
        var touched = false
        for i in cal.components.indices where cal.components[i].name == "VEVENT" {
            cal.components[i].properties.removeAll { $0.name == "ORGANIZER" || $0.name == "ATTENDEE" }
            cal.components[i].properties.append(ICalProperty(name: "ORGANIZER", params: params(organizer), value: "mailto:" + organizer.address))
            for a in attendees {
                var p = params(a.address)
                p["PARTSTAT"] = a.status.rawValue
                p["ROLE"] = a.address.address.caseInsensitiveCompare(organizer.address) == .orderedSame ? "CHAIR" : "REQ-PARTICIPANT"
                cal.components[i].properties.append(ICalProperty(name: "ATTENDEE", params: p, value: "mailto:" + a.address.address))
            }
            touched = true
        }
        return touched ? serialize(cal) + "\r\n" : nil
    }
}

extension ICalWriter {
    /// Laat de server (RFC 6638) wel of geen mail sturen voor deze afspraak. Met
    /// SCHEDULE-AGENT=CLIENT op de organisator stuurt Nextcloud geen antwoord namens jou.
    public static func setOrganizerScheduleAgent(ics: String, client: Bool) -> String? {
        guard var cal = ICalParser.parse(ics) else { return nil }
        var found = false
        for i in cal.components.indices where cal.components[i].name == "VEVENT" {
            for j in cal.components[i].properties.indices where cal.components[i].properties[j].name == "ORGANIZER" {
                if client { cal.components[i].properties[j].params["SCHEDULE-AGENT"] = "CLIENT" }
                else { cal.components[i].properties[j].params["SCHEDULE-AGENT"] = nil }
                found = true
            }
        }
        return found ? serialize(cal) + "\r\n" : nil
    }

    /// Een uitnodiging uit een mail klaarmaken voor je eigen agenda: zonder METHOD, met jouw
    /// antwoord, en de organisator op SCHEDULE-AGENT=CLIENT. De server stuurt dan geen
    /// antwoord namens jou; dat doet Mailtijd zelf (één mail, eventueel met bericht).
    public static func prepareImport(ics: String, attendee email: String, status: Attendee.Status) -> String? {
        guard var cal = ICalParser.parse(ics), cal.name == "VCALENDAR" else { return nil }
        cal.properties.removeAll { $0.name == "METHOD" }
        let stripped = serialize(cal) + "\r\n"
        let answered = setParticipation(ics: stripped, attendee: email, status: status) ?? stripped
        return setOrganizerScheduleAgent(ics: answered, client: true) ?? answered
    }

    /// Staat de organisator op SCHEDULE-AGENT=CLIENT? Dan mailt de server niets.
    public static func organizerIsClientScheduled(ics: String) -> Bool {
        guard let cal = ICalParser.parse(ics) else { return false }
        return cal.descendants(named: "VEVENT").contains { ($0.first("ORGANIZER")?.params["SCHEDULE-AGENT"] ?? "").uppercased() == "CLIENT" }
    }
}

extension ICalendarDocument {
    /// Alle VEVENTs uit een calendar-data-blob.
    public static func events(from ics: String, defaultZone: TimeZone = .current) -> [CalendarEvent] {
        guard let root = ICalParser.parse(ics) else { return [] }
        let tzs = root.descendants(named: "VTIMEZONE")
        let vevents = root.name == "VEVENT" ? [root] : root.descendants(named: "VEVENT")
        return vevents.compactMap { CalendarEvent.from($0, vtimezones: tzs, defaultZone: defaultZone) }
    }
}

public enum ICalendarDocument {}
