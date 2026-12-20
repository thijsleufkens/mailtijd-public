import Foundation
import Testing
@testable import MailtijdKit

@Suite("Agenda")
struct CalendarTests {
    let ams = TimeZone(identifier: "Europe/Amsterdam")!

    func d(_ s: String, _ tz: TimeZone? = nil) -> Date {
        ICalDateTime.parseValue(s, isDate: false, timeZone: tz ?? ams)!
    }

    func occ(_ rule: String, start: String, until end: String) -> [Date] {
        let r = RecurrenceRule.parse(rule, timeZone: ams)!
        return r.occurrences(start: d(start), timeZone: ams, rangeEnd: d(end))
    }

    @Test func ontvouwenEnEscapes() throws {
        let ics = "BEGIN:VCALENDAR\r\nBEGIN:VEVENT\r\nUID:1\r\nSUMMARY:Overleg\\, deel 2\\nmet \r\n koffie\r\nLOCATION;LANGUAGE=nl:\"Kamer: 3\"\r\nDTSTART;TZID=\"W. Europe Standard Time\":20261221T093000\r\nDTEND;TZID=W. Europe Standard Time:20261221T103000\r\nEND:VEVENT\r\nEND:VCALENDAR\r\n"
        let evs = ICalendarDocument.events(from: ics)
        let e = try #require(evs.first)
        #expect(e.summary == "Overleg, deel 2\nmet koffie")
        #expect(e.location == "\"Kamer: 3\"")
        #expect(e.start == d("20261221T093000"))
        #expect(e.duration == 3600)
        #expect(e.timeZone.identifier == "Europe/Amsterdam")
    }

    @Test func heleDagEnDuur() throws {
        let ics = "BEGIN:VCALENDAR\nBEGIN:VEVENT\nUID:2\nDTSTART;VALUE=DATE:20261225\nDTEND;VALUE=DATE:20261227\nSUMMARY:Kerst\nEND:VEVENT\nBEGIN:VEVENT\nUID:3\nDTSTART:20261221T080000Z\nDURATION:PT1H30M\nEND:VEVENT\nEND:VCALENDAR\n"
        let evs = ICalendarDocument.events(from: ics, defaultZone: ams)
        #expect(evs.count == 2)
        #expect(evs[0].isAllDay)
        #expect(evs[0].duration == 2 * 86400)
        #expect(evs[1].start == d("20261221T080000", TimeZone(identifier: "UTC")!))
        #expect(evs[1].duration == 5400)
    }

    @Test func wekelijksMetZomertijd() {
        // Elke maandag 09:00 Amsterdamse tijd, over de omschakeling in maart heen
        let ds = occ("FREQ=WEEKLY;BYDAY=MO;COUNT=4", start: "20270315T090000", until: "20280101T000000")
        #expect(ds.count == 4)
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = ams
        #expect(ds.allSatisfy { cal.component(.hour, from: $0) == 9 })
        #expect(cal.component(.day, from: ds[3]) == 5) // 5 april
    }

    @Test func werkdagenMetInterval() {
        let ds = occ("FREQ=WEEKLY;INTERVAL=2;BYDAY=MO,WE,FR", start: "20261221T100000", until: "20270110T000000")
        let days = ds.map { Calendar.current.dateComponents(in: ams, from: $0).day! }
        #expect(days == [21, 23, 25, 4, 6, 8])
    }

    @Test func maandelijksLaatsteVrijdagEnSetpos() {
        let ds = occ("FREQ=MONTHLY;BYDAY=-1FR;COUNT=3", start: "20261225T150000", until: "20280101T000000")
        let days = ds.map { Calendar.current.dateComponents(in: ams, from: $0) }.map { "\($0.month!)-\($0.day!)" }
        #expect(days == ["12-25", "1-29", "2-26"])
        // Laatste werkdag van de maand (Outlook-stijl)
        let ws = occ("FREQ=MONTHLY;BYDAY=MO,TU,WE,TH,FR;BYSETPOS=-1", start: "20261231T090000", until: "20270401T000000")
        let wdays = ws.map { Calendar.current.dateComponents(in: ams, from: $0) }.map { "\($0.month!)-\($0.day!)" }
        #expect(wdays == ["12-31", "1-29", "2-26", "3-31"])
    }

    @Test func maandelijks31SlaatKorteMaandenOver() {
        let ds = occ("FREQ=MONTHLY;BYMONTHDAY=31", start: "20270131T090000", until: "20270601T000000")
        let months = ds.map { Calendar.current.dateComponents(in: ams, from: $0).month! }
        #expect(months == [1, 3, 5])
    }

    @Test func jaarlijksEnUntil() {
        let ds = occ("FREQ=YEARLY;UNTIL=20290101T000000Z", start: "20260229T120000".replacingOccurrences(of: "0229", with: "0228"), until: "20400101T000000")
        #expect(ds.count == 3)
        let dd = occ("FREQ=DAILY;UNTIL=20261223", start: "20261221T090000", until: "20270101T000000")
        #expect(dd.count == 3)
    }

    @Test func uitbreidenMetUitzonderingen() throws {
        let ics = """
        BEGIN:VCALENDAR
        BEGIN:VEVENT
        UID:standup
        DTSTART;TZID=Europe/Amsterdam:20261221T091500
        DTEND;TZID=Europe/Amsterdam:20261221T093000
        RRULE:FREQ=DAILY;BYDAY=MO,TU,WE,TH,FR
        EXDATE;TZID=Europe/Amsterdam:20261225T091500
        SUMMARY:Stand-up
        END:VEVENT
        BEGIN:VEVENT
        UID:standup
        RECURRENCE-ID;TZID=Europe/Amsterdam:20261222T091500
        DTSTART;TZID=Europe/Amsterdam:20261222T110000
        DTEND;TZID=Europe/Amsterdam:20261222T111500
        SUMMARY:Stand-up (later)
        END:VEVENT
        BEGIN:VEVENT
        UID:standup
        RECURRENCE-ID;TZID=Europe/Amsterdam:20261223T091500
        DTSTART;TZID=Europe/Amsterdam:20261223T091500
        DTEND;TZID=Europe/Amsterdam:20261223T093000
        STATUS:CANCELLED
        SUMMARY:Stand-up
        END:VEVENT
        END:VCALENDAR
        """
        let evs = ICalendarDocument.events(from: ics)
        let occ = EventExpander.expand(evs, calendarID: "werk", from: d("20261221T000000"), to: d("20261228T000000"))
        let labels = occ.map { o -> String in
            let c = Calendar.current.dateComponents(in: ams, from: o.start)
            return "\(c.day!) \(c.hour!):\(c.minute!) \(o.event.summary)"
        }
        #expect(labels == ["21 9:15 Stand-up", "22 11:0 Stand-up (later)", "24 9:15 Stand-up"])
        #expect(occ[1].originalStart == d("20261222T091500"))
    }

    @Test func meerdaagsBinnenVenster() {
        let ics = "BEGIN:VCALENDAR\nBEGIN:VEVENT\nUID:v\nDTSTART;VALUE=DATE:20261224\nDTEND;VALUE=DATE:20270102\nSUMMARY:Vakantie\nEND:VEVENT\nEND:VCALENDAR"
        let occ = EventExpander.expand(ICalendarDocument.events(from: ics, defaultZone: ams), calendarID: "w", from: d("20261228T000000"), to: d("20261229T000000"))
        #expect(occ.count == 1)
    }

    @Test func schrijvenEnTerugLezen() throws {
        let draft = EventDraft(summary: "Klant, overleg; ronde 2", location: "Venlo", notes: "Agenda:\n1. offerte", start: d("20270105T140000"), end: d("20270105T150000"), timeZone: ams, rrule: "FREQ=WEEKLY;COUNT=3", alarmMinutesBefore: 10)
        let ics = ICalWriter.newEvent(draft, uid: "abc", now: d("20261219T120000"))
        #expect(ics.contains("BEGIN:VTIMEZONE"))
        #expect(ics.split(separator: "\r\n").allSatisfy { $0.utf8.count <= 75 })
        let e = try #require(ICalendarDocument.events(from: ics).first)
        #expect(e.summary == "Klant, overleg; ronde 2")
        #expect(e.notes == "Agenda:\n1. offerte")
        #expect(e.start == draft.start)
        #expect(e.rrule?.count == 3)

        var changed = draft
        changed.summary = "Verzet"
        changed.start = d("20270105T160000")
        changed.end = d("20270105T170000")
        let upd = try #require(ICalWriter.update(ics: ics, with: changed, now: d("20261220T120000")))
        let e2 = try #require(ICalendarDocument.events(from: upd).first)
        #expect(e2.summary == "Verzet")
        #expect(e2.start == changed.start)
        #expect(e2.sequence == 1)
        #expect(upd.contains("BEGIN:VALARM")) // alarm blijft staan

        let ex = try #require(ICalWriter.excludeOccurrence(ics: upd, originalStart: d("20270112T160000")))
        let e3 = try #require(ICalendarDocument.events(from: ex).first)
        #expect(e3.exdates.contains(d("20270112T160000")))
    }

    @Test func deelnameZetten() throws {
        let ics = "BEGIN:VCALENDAR\r\nBEGIN:VEVENT\r\nUID:u\r\nDTSTART:20270105T130000Z\r\nATTENDEE;CN=Thijs;PARTSTAT=NEEDS-ACTION;RSVP=TRUE:mailto:thijs@datawijs.nl\r\nEND:VEVENT\r\nEND:VCALENDAR\r\n"
        let out = try #require(ICalWriter.setParticipation(ics: ics, attendee: "Thijs@Datawijs.nl", status: .accepted))
        let e = try #require(ICalendarDocument.events(from: out).first)
        #expect(e.attendees.first?.status == .accepted)
    }

    @Test func uitnodigingBeantwoorden() throws {
        let invite = "BEGIN:VCALENDAR\r\nMETHOD:REQUEST\r\nBEGIN:VEVENT\r\nUID:inv-1\r\nSEQUENCE:2\r\nDTSTART:20270105T130000Z\r\nDTEND:20270105T140000Z\r\nSUMMARY:Kwartaalreview\r\nORGANIZER;CN=Renée:mailto:renee@klant.nl\r\nATTENDEE;PARTSTAT=NEEDS-ACTION:mailto:thijs@datawijs.nl\r\nATTENDEE;PARTSTAT=ACCEPTED:mailto:piet@klant.nl\r\nEND:VEVENT\r\nEND:VCALENDAR\r\n"
        let reply = try #require(ICalWriter.reply(to: invite, attendee: "thijs@datawijs.nl", name: "Thijs Leufkens", status: .accepted))
        #expect(reply.contains("METHOD:REPLY"))
        #expect(!reply.contains("piet@klant.nl"))
        let e = try #require(ICalendarDocument.events(from: reply).first)
        #expect(e.uid == "inv-1")
        #expect(e.sequence == 2)
        #expect(e.attendees.count == 1)
        #expect(e.attendees.first?.status == .accepted)
        #expect(e.organizer?.address == "renee@klant.nl")

        var out = OutgoingMessage(from: EmailAddress(address: "thijs@datawijs.nl"), to: [EmailAddress(address: "renee@klant.nl")], subject: "Geaccepteerd: Kwartaalreview", body: "Tot dan.")
        out.calendar = (method: "REPLY", ics: reply)
        let parsed = ParsedMessage.parse(MessageBuilder.build(out).bytes)
        #expect(parsed.calendarInvite?.contains("METHOD:REPLY") == true)
        #expect(parsed.plainText?.hasPrefix("Tot dan.") == true)
    }

    @Test func videoLink() {
        #expect(ConferenceLink.find(in: [nil, "Zie https://teams.microsoft.com/l/meetup-join/19%3a abc", nil])?.host == "teams.microsoft.com")
        #expect(ConferenceLink.find(in: ["https://voorbeeld.suite.soverin.nl/call/k3x9"])?.path == "/call/k3x9")
        #expect(ConferenceLink.find(in: ["https://example.com"]) == nil)
    }
}
