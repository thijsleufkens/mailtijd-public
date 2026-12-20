import Foundation
import Testing
@testable import MailtijdKit

@Suite("Opgemaakte mail en uitnodigingen")
struct ComposeAndInviteTests {
    let me = EmailAddress(name: "Thijs Leufkens", address: "thijs@datawijs.nl")
    let klant = EmailAddress(name: "Renée de Vries", address: "renee@klant.nl")

    // MARK: - HTML-mail

    @Test func htmlMetInlinePlaatjeEnBijlage() {
        var m = OutgoingMessage(from: me, to: [klant], subject: "Cijfers", body: "Zie tabel",
                                attachments: [(filename: "a.pdf", mimeType: "application/pdf", data: [1, 2, 3])])
        m.html = "<p>Zie <b>tabel</b></p><img src=\"cid:plaatje1@datawijs.nl\">"
        m.inlineImages = [(contentID: "plaatje1@datawijs.nl", mimeType: "image/png", data: [0x89, 0x50, 0x4E, 0x47])]
        let raw = MessageBuilder.build(m).bytes
        let text = String(decoding: raw, as: UTF8.self)
        #expect(text.contains("multipart/mixed"))
        #expect(text.contains("multipart/alternative"))
        #expect(text.contains("multipart/related"))
        #expect(text.contains("Content-ID: <plaatje1@datawijs.nl>"))

        let parsed = ParsedMessage.parse(raw)
        #expect(parsed.plainText?.contains("Zie tabel") == true)
        #expect(parsed.html?.contains("<b>tabel</b>") == true)
        #expect(parsed.visibleAttachments.map(\.filename) == ["a.pdf"])
        #expect(parsed.attachments.contains { $0.isInline && $0.contentID == "plaatje1@datawijs.nl" })
    }

    @Test func alleenTekstBlijftEenvoudig() {
        let m = OutgoingMessage(from: me, to: [klant], subject: "Hoi", body: "Gewoon tekst")
        let text = String(decoding: MessageBuilder.build(m).bytes, as: UTF8.self)
        #expect(!text.contains("multipart"))
        #expect(ParsedMessage.parse(Array(text.utf8)).plainText?.contains("Gewoon tekst") == true)
    }

    @Test func uitnodigingInAlternative() {
        var m = OutgoingMessage(from: me, to: [klant], subject: "Uitnodiging", body: "Overleg")
        m.calendar = (method: "REQUEST", ics: "BEGIN:VCALENDAR\r\nMETHOD:REQUEST\r\nEND:VCALENDAR\r\n")
        let text = String(decoding: MessageBuilder.build(m).bytes, as: UTF8.self)
        #expect(text.contains("multipart/alternative"))
        #expect(text.contains("text/calendar; charset=utf-8; method=REQUEST"))
    }

    @Test func dataPlaatjesWordenCid() {
        let png = Data([0x89, 0x50, 0x4E, 0x47]).base64EncodedString()
        let html = "<p>a</p><img src=\"data:image/png;base64,\(png)\"><img src='data:image/png;base64,\(png)'>"
        let (out, images) = HTMLCompose.extractInlineImages(html, domain: "datawijs.nl")
        #expect(images.count == 1)
        #expect(images[0].mimeType == "image/png")
        #expect(images[0].data == [0x89, 0x50, 0x4E, 0x47])
        #expect(!out.contains("data:"))
        #expect(out.components(separatedBy: "cid:\(images[0].contentID)").count == 3)
    }

    @Test func handtekeningMetLinks() {
        let sig = """
        Groeten,

        Thijs Leufkens
        06 123 87 312
        thijs@datawijs.nl
        [www.datawijs.nl](https://www.datawijs.nl)
        https://www.linkedin.com/in/thijsleufkens/
        """
        let html = HTMLCompose.fromPlain(sig)
        #expect(html.contains("<a href=\"mailto:thijs@datawijs.nl\">thijs@datawijs.nl</a>"))
        #expect(html.contains("<a href=\"https://www.datawijs.nl\">www.datawijs.nl</a>"))
        #expect(html.contains("<a href=\"https://www.linkedin.com/in/thijsleufkens/\">"))
        #expect(html.contains("Groeten,<br><br>Thijs"))
        #expect(HTMLCompose.fromPlain("a < b & c") == "a &lt; b &amp; c")
    }

    @Test func tegenvoorstel() throws {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let draft = EventDraft(summary: "Overleg", start: start, end: start.addingTimeInterval(3600),
                               attendees: [EmailAddress(name: "Ik", address: "ik@datawijs.nl")],
                               organizer: EmailAddress(name: "Org", address: "org@klant.nl"))
        let ics = ICalWriter.newEvent(draft, uid: "abc")
        let nieuw = start.addingTimeInterval(86400)
        let c = try #require(ICalWriter.counter(to: ics, attendee: "ik@datawijs.nl", name: "Ik", start: nieuw, end: nieuw.addingTimeInterval(1800), comment: "Kan het morgen?"))
        #expect(c.contains("METHOD:COUNTER"))
        #expect(c.contains("UID:abc"))
        #expect(c.contains("ORGANIZER"))
        #expect(c.contains("COMMENT:Kan het morgen?"))
        let ev = try #require(ICalendarDocument.events(from: c).first)
        #expect(ev.start == nieuw)
        #expect(ev.end == nieuw.addingTimeInterval(1800))
    }

    @Test func deelnemersTerugzetten() throws {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let ics = ICalWriter.newEvent(EventDraft(summary: "Studiedag", start: start, end: start.addingTimeInterval(3600)), uid: "x1")
        let anna = EmailAddress(name: "Anna de Vries", address: "anna@voorbeeld.nl")
        let ik = EmailAddress(name: "Thijs Leufkens", address: "thijs@datawijs.nl")
        let out = try #require(ICalWriter.restorePeople(ics: ics, organizer: anna, attendees: [(anna, .accepted), (ik, .accepted)]))
        let ev = try #require(ICalendarDocument.events(from: out).first)
        #expect(ev.organizer?.address == "anna@voorbeeld.nl")
        #expect(ev.attendees.count == 2)
        #expect(ev.attendees.allSatisfy { $0.status == .accepted })
        #expect(out.contains("SCHEDULE-AGENT=CLIENT"))
        #expect(!ICalWriter.serverScheduled(ics: out))
        // Nog een keer: niet verdubbelen
        let twice = try #require(ICalWriter.restorePeople(ics: out, organizer: anna, attendees: [(anna, .accepted), (ik, .accepted)]))
        #expect(ICalendarDocument.events(from: twice).first?.attendees.count == 2)
    }

    @Test func antwoordZonderServermail() throws {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let ics = ICalWriter.newEvent(EventDraft(summary: "Overleg", start: start, end: start.addingTimeInterval(3600),
                                                 attendees: [EmailAddress(name: nil, address: "ik@voorbeeld.nl")],
                                                 organizer: EmailAddress(name: "Anna", address: "anna@voorbeeld.nl")), uid: "y1")
        #expect(!ICalWriter.organizerIsClientScheduled(ics: ics))
        let stil = try #require(ICalWriter.setOrganizerScheduleAgent(ics: ics, client: true))
        #expect(ICalWriter.organizerIsClientScheduled(ics: stil))
        let terug = try #require(ICalWriter.setOrganizerScheduleAgent(ics: stil, client: false))
        #expect(!ICalWriter.organizerIsClientScheduled(ics: terug))
        #expect(ICalendarDocument.events(from: terug).first?.organizer?.address == "anna@voorbeeld.nl")
        let reply = try #require(ICalWriter.reply(to: ics, attendee: "ik@voorbeeld.nl", name: "Ik", status: .declined, comment: "Lukt niet, sorry"))
        #expect(reply.contains("COMMENT:Lukt niet\\, sorry"))
        #expect(reply.contains("PARTSTAT=DECLINED"))
    }

    @Test func uitnodigingImporteren() throws {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let ics = ICalWriter.newEvent(EventDraft(summary: "Lunch", start: start, end: start.addingTimeInterval(3600),
                                                 attendees: [EmailAddress(name: nil, address: "ik@voorbeeld.nl")],
                                                 organizer: EmailAddress(name: "Anna", address: "anna@voorbeeld.nl")), uid: "z1")
        let invite = try #require(ICalWriter.scheduling(ics: ics, method: "REQUEST"))
        #expect(invite.contains("METHOD:REQUEST"))
        let out = try #require(ICalWriter.prepareImport(ics: invite, attendee: "ik@voorbeeld.nl", status: .accepted))
        #expect(!out.contains("METHOD:"))
        #expect(ICalWriter.organizerIsClientScheduled(ics: out))
        #expect(ICalendarDocument.events(from: out).first?.attendees.first { $0.address.address == "ik@voorbeeld.nl" }?.status == .accepted)
    }

    @Test func citaatZonderScripts() {
        let html = """
        <html><head><style>p{color:red}</style><script>alert(1)</script></head>
        <body onload="x()"><p onclick='evil()'>Hallo <a href="javascript:alert(1)">klik</a></p>
        <table><tr><td>1</td></tr></table><script src="x.js"></script></body></html>
        """
        let f = HTMLCompose.bodyFragment(html)
        #expect(!f.lowercased().contains("script"))
        #expect(!f.contains("onclick"))
        #expect(!f.contains("javascript:"))
        #expect(!f.contains("color:red"))
        #expect(f.contains("<table><tr><td>1</td></tr></table>"))
        #expect(f.contains("<p>Hallo"))
    }

    // MARK: - Uitnodigingen

    func draft(attendees: [EmailAddress]?) -> EventDraft {
        EventDraft(summary: "Overleg", start: Date(timeIntervalSince1970: 1_800_000_000),
                   end: Date(timeIntervalSince1970: 1_800_003_600), timeZone: TimeZone(identifier: "Europe/Amsterdam")!,
                   attendees: attendees, organizer: me, meetingURL: "https://meet.jit.si/datawijs-abc")
    }

    @Test func nieuweAfspraakMetGenodigden() {
        let ics = ICalWriter.newEvent(draft(attendees: [klant]))
        #expect(ics.contains("ORGANIZER;CN=Thijs Leufkens:mailto:thijs@datawijs.nl"))
        #expect(ics.contains("mailto:renee@klant.nl"))
        #expect(ics.contains("RSVP=TRUE"))
        #expect(ics.contains("URL:https://meet.jit.si/datawijs-abc"))
        let ev = ICalParser.parse(ics)!.descendants(named: "VEVENT").first.flatMap { CalendarEvent.from($0, vtimezones: []) }
        #expect(ev?.organizer?.address == "thijs@datawijs.nl")
        #expect(Set(ev?.attendees.map(\.address.address) ?? []) == ["thijs@datawijs.nl", "renee@klant.nl"])
        #expect(ev?.conferenceURL?.absoluteString == "https://meet.jit.si/datawijs-abc")
    }

    @Test func zonderGenodigdenGeenOrganisator() {
        let ics = ICalWriter.newEvent(draft(attendees: []))
        #expect(!ics.contains("ORGANIZER"))
        #expect(!ics.contains("ATTENDEE"))
    }

    @Test func wijzigenBehoudtAntwoordEnVerwijdertAfvallers() {
        let jan = EmailAddress(name: nil, address: "jan@klant.nl")
        var ics = ICalWriter.newEvent(draft(attendees: [klant, jan]))
        ics = ICalWriter.setParticipation(ics: ics, attendee: "renee@klant.nl", status: .accepted)!
        let updated = ICalWriter.update(ics: ics, with: draft(attendees: [klant]))!
        #expect(!updated.contains("jan@klant.nl"))
        let ev = ICalParser.parse(updated)!.descendants(named: "VEVENT").first.flatMap { CalendarEvent.from($0, vtimezones: []) }
        #expect(ev?.attendees.first { $0.address.address == "renee@klant.nl" }?.status == .accepted)
        // nil = deelnemers ongemoeid
        let untouched = ICalWriter.update(ics: updated, with: draft(attendees: nil))!
        #expect(untouched.contains("renee@klant.nl"))
    }

    @Test func serverHeeftUitgenodigd() {
        let ics = ICalWriter.newEvent(draft(attendees: [klant]))
        #expect(!ICalWriter.serverScheduled(ics: ics))
        let sent = ics.replacingOccurrences(of: "RSVP=TRUE", with: "RSVP=TRUE;SCHEDULE-STATUS=1.1")
        #expect(ICalWriter.serverScheduled(ics: sent))
    }

    @Test func afzeggingMetCancel() {
        let ics = ICalWriter.newEvent(draft(attendees: [klant]))
        let cancel = ICalWriter.scheduling(ics: ics, method: "CANCEL")!
        #expect(cancel.contains("METHOD:CANCEL"))
        #expect(cancel.contains("STATUS:CANCELLED"))
        #expect(cancel.contains("SEQUENCE:1"))
        #expect(ICalWriter.scheduling(ics: ics, method: "REQUEST")!.contains("METHOD:REQUEST"))
    }
}
