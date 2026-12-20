#if os(Linux)
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import MailtijdKit

/// Tegen echte servers (Dovecot + Radicale), zie scripts/integratie/. Draait alleen als
/// MAILTIJD_IMAP_HOST en MAILTIJD_CALDAV_URL gezet zijn.
@Suite("Integratie", .serialized)
struct IntegrationTests {
    static let imapHost = ProcessInfo.processInfo.environment["MAILTIJD_IMAP_HOST"]
    static let caldavURL = ProcessInfo.processInfo.environment["MAILTIJD_CALDAV_URL"]

    let creds = MailCredentials(username: "thijs@datawijs.nl", password: "geheim")

    func connect() async throws -> IMAPClient {
        try await IMAPClient.connect(endpoint: Endpoint(host: Self.imapHost!, port: 143, tls: false), credentials: creds, connector: PlainTCPConnector())
    }

    @Test(.enabled(if: imapHost != nil)) func imapRondgang() async throws {
        let client = try await connect()
        let boxes = try await client.listMailboxes()
        #expect(boxes.first?.role == .inbox)
        #expect(boxes.contains { $0.role == .sent })
        #expect(boxes.contains { $0.role == .trash })

        let msg = OutgoingMessage(
            from: EmailAddress(name: "Renée de Vries", address: "renee@klant.nl"),
            to: [EmailAddress(name: "Thijs", address: "thijs@datawijs.nl")],
            subject: "Offerte € 2027 — ronde 2",
            body: "Hoi Thijs,\n\nZie bijlage.\n",
            attachments: [(filename: "offerte.pdf", mimeType: "application/pdf", data: Array("%PDF-1.4 test".utf8))]
        )
        let (bytes, _) = MessageBuilder.build(msg)
        try await client.append(mailbox: "INBOX", message: bytes, flags: [])
        try await client.append(mailbox: "INBOX", message: MessageBuilder.build(OutgoingMessage(from: EmailAddress(address: "nieuwsbrief@x.nl"), to: [], subject: "Nieuws", body: "x")).bytes, flags: [])

        let list = try await client.fetchRecent(mailbox: "INBOX", limit: 50)
        let offerte = try #require(list.first { $0.subject.hasPrefix("Offerte") })
        #expect(offerte.subject == "Offerte € 2027 — ronde 2")
        #expect(offerte.from.first?.name == "Renée de Vries")
        #expect(offerte.hasAttachments)
        #expect(!offerte.isSeen)

        let raw = try await client.fetchRaw(mailbox: "INBOX", uid: offerte.uid)
        let parsed = ParsedMessage.parse(raw)
        #expect(parsed.plainText?.contains("Zie bijlage.") == true)
        #expect(parsed.visibleAttachments.first?.data == Array("%PDF-1.4 test".utf8))
        // BODY.PEEK mag het bericht niet gelezen maken
        let flagsNa = try await client.fetchFlags(mailbox: "INBOX", uids: offerte.uid...offerte.uid)
        #expect(flagsNa[offerte.uid]?.contains("\\Seen") == false)

        try await client.setFlags(mailbox: "INBOX", uids: [offerte.uid], add: true, flags: ["\\Seen", "\\Flagged"])
        let flags = try await client.fetchFlags(mailbox: "INBOX", uids: offerte.uid...offerte.uid)
        #expect(flags[offerte.uid] == ["\\Seen", "\\Flagged"])

        let found = try await client.search(mailbox: "INBOX", text: "bijlage")
        #expect(found.contains(offerte.uid))
        let foundUTF8 = try await client.search(mailbox: "INBOX", text: "Renée")
        #expect(foundUTF8.contains(offerte.uid))

        let trash = try #require(boxes.first { $0.role == .trash })
        try await client.move(mailbox: "INBOX", uids: [offerte.uid], to: trash.path)
        let after = try await client.fetchRecent(mailbox: "INBOX", limit: 50)
        #expect(!after.contains { $0.uid == offerte.uid })
        let inTrash = try await client.fetchRecent(mailbox: trash.path, limit: 10)
        #expect(inTrash.contains { $0.subject.hasPrefix("Offerte") })

        let newer = try await client.fetchNewer(mailbox: "INBOX", than: after.map(\.uid).max() ?? 0)
        #expect(newer.isEmpty)
        await client.logout()
    }

    @Test(.enabled(if: imapHost != nil)) func idleZietNieuwePost() async throws {
        let watcher = try await connect()
        _ = try await watcher.select("INBOX")
        let waiter = Task { try await watcher.waitForChanges(mailbox: "INBOX", timeout: .seconds(20)) }
        try await Task.sleep(for: .milliseconds(500))
        let other = try await connect()
        try await other.append(mailbox: "INBOX", message: MessageBuilder.build(OutgoingMessage(from: EmailAddress(address: "a@b.nl"), to: [], subject: "Ping", body: "x")).bytes, flags: [])
        let changed = try await waiter.value
        #expect(changed)
        await other.logout()
        await watcher.logout()
    }

    @Test(.enabled(if: caldavURL != nil)) func caldavRondgang() async throws {
        let base = URL(string: Self.caldavURL!)!
        let client = CalDAVClient(baseURL: base, credentials: MailCredentials(username: "thijs", password: "geheim"))
        // Agenda aanmaken (Soverin heeft er al een; Radicale begint leeg)
        let calURL = base.appendingPathComponent("thijs/werk/")
        let mk = """
        <?xml version="1.0" encoding="utf-8"?>
        <c:mkcalendar xmlns:d="DAV:" xmlns:c="urn:ietf:params:xml:ns:caldav"><d:set><d:prop><d:displayname>Werk</d:displayname></d:prop></d:set></c:mkcalendar>
        """
        _ = try await client.request("MKCALENDAR", calURL, body: mk)

        let home = try await client.discoverCalendarHome()
        let cals = try await client.listCalendars(home: home)
        let werk = try #require(cals.first { $0.name == "Werk" })
        #expect(!werk.readOnly)

        let ams = TimeZone(identifier: "Europe/Amsterdam")!
        let start = ICalDateTime.parseValue("20270105T140000", isDate: false, timeZone: ams)!
        let draft = EventDraft(summary: "Klantoverleg", location: "Venlo", start: start, end: start.addingTimeInterval(3600), timeZone: ams, rrule: "FREQ=WEEKLY;COUNT=3")
        let uid = "test-\(UUID().uuidString)"
        let url = CalDAVClient.newEventURL(in: werk.url, uid: uid)
        let etag1 = try await client.put(ICalWriter.newEvent(draft, uid: uid), at: url, etag: nil)

        let window = (start.addingTimeInterval(-86400), start.addingTimeInterval(30 * 86400))
        let remote = try await client.events(in: werk.url, from: window.0, to: window.1)
        let mine = try #require(remote.first { $0.ics.contains(uid) })
        let occ = EventExpander.expand(ICalendarDocument.events(from: mine.ics), calendarID: werk.id, from: window.0, to: window.1)
        #expect(occ.count == 3)
        #expect(occ.first?.start == start)

        // Wijzigen met de juiste ETag, daarna met een verouderde → conflict
        var changed = draft
        changed.summary = "Klantoverleg (verzet)"
        let upd = try #require(ICalWriter.update(ics: mine.ics, with: changed))
        let etag2 = try await client.put(upd, at: url, etag: mine.etag ?? etag1)
        await #expect(throws: CalDAVError.conflict) {
            try await client.put(upd, at: url, etag: "\"verouderd\"")
        }
        let again = try await client.events(in: werk.url, from: window.0, to: window.1)
        #expect(again.first { $0.ics.contains(uid) }?.ics.contains("Klantoverleg (verzet)") == true)

        let latest = again.first { $0.ics.contains(uid) }?.etag ?? etag2
        try await client.delete(at: url, etag: latest)
        let gone = try await client.events(in: werk.url, from: window.0, to: window.1)
        #expect(!gone.contains { $0.ics.contains(uid) })
    }
}
#endif
