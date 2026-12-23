import Foundation
import Testing
@testable import MailtijdKit

/// Nep-server: antwoordt per ontvangen commando met een script.
final class ScriptedStream: ByteStream, @unchecked Sendable {
    private let lock = NSLock()
    private var outbox: [[UInt8]] = []
    private var waiting: CheckedContinuation<[UInt8], Error>?
    private(set) var sent: [String] = []
    /// Krijgt elke verzonden regel (zonder CRLF) en geeft de bytes die de server terugstuurt.
    let respond: @Sendable (String) -> String?

    init(greeting: String, respond: @escaping @Sendable (String) -> String?) {
        self.respond = respond
        outbox.append(Array(greeting.utf8))
    }

    private var pendingLine = ""

    func send(_ bytes: [UInt8]) async throws {
        let replies = collectReplies(bytes)
        for r in replies { push(Array(r.utf8)) }
    }

    private func collectReplies(_ bytes: [UInt8]) -> [String] {
        lock.withLock {
            var replies: [String] = []
            pendingLine += String(decoding: bytes, as: UTF8.self)
            while let r = pendingLine.range(of: "\r\n") {
                let line = String(pendingLine[..<r.lowerBound])
                pendingLine.removeSubrange(..<r.upperBound)
                sent.append(line)
                if let reply = respond(line) { replies.append(reply) }
            }
            return replies
        }
    }

    func push(_ bytes: [UInt8]) {
        lock.lock()
        if let w = waiting {
            waiting = nil
            lock.unlock()
            w.resume(returning: bytes)
            return
        }
        outbox.append(bytes)
        lock.unlock()
    }

    func receive() async throws -> [UInt8] {
        try await withCheckedThrowingContinuation { c in
            lock.lock()
            if !outbox.isEmpty {
                let b = outbox.removeFirst()
                lock.unlock()
                c.resume(returning: b)
            } else {
                waiting = c
                lock.unlock()
            }
        }
    }

    func close() async { push([]) }
}

@Suite("IMAP")
struct IMAPTests {
    @Test func tokenizerLijstenLiteralsEnSecties() throws {
        let raw = Array("(UID 7 FLAGS (\\Seen $Label1) BODY[HEADER.FIELDS (SUBJECT)] {5}\r\nHallo X NIL \"a \\\"b\\\"\")".utf8)
        var t = IMAPTokenizer(raw)
        let v = try t.readValue()
        let l = try #require(v.asList)
        #expect(l[0] == .atom("UID"))
        #expect(l[1].asInt == 7)
        #expect(l[3].asList == [.atom("\\Seen"), .atom("$Label1")])
        #expect(l[4] == .atom("BODY[HEADER.FIELDS (SUBJECT)]"))
        #expect(l[5] == .string(Array("Hallo".utf8)))
        #expect(l[6] == .atom("X"))
        #expect(l[7].isNil)
        #expect(l[8].asString == "a \"b\"")
    }

    @Test func untaggedVarianten() {
        #expect(IMAPConnection.parseUntagged(Array("* 23 EXISTS".utf8)) == .exists(23))
        #expect(IMAPConnection.parseUntagged(Array("* OK [UIDVALIDITY 3857529045] UIDs valid".utf8)) == .condition(status: "OK", code: "UIDVALIDITY 3857529045", text: "UIDs valid"))
        #expect(IMAPConnection.parseUntagged(Array("* LIST (\\HasNoChildren \\Sent) \"/\" \"Verzonden items\"".utf8)) == .list(attributes: ["\\HasNoChildren", "\\Sent"], delimiter: "/", name: "Verzonden items"))
        #expect(IMAPConnection.parseUntagged(Array("* SEARCH 2 84 882".utf8)) == .search([2, 84, 882]))
        #expect(IMAPConnection.parseUntagged(Array("* STATUS INBOX (MESSAGES 231 UNSEEN 4)".utf8)) == .status(mailbox: "INBOX", values: ["MESSAGES": 231, "UNSEEN": 4]))
    }

    @Test func literalLengte() {
        #expect(IMAPConnection.trailingLiteralLength(Array("* 1 FETCH (BODY[] {123}".utf8)) == 123)
        #expect(IMAPConnection.trailingLiteralLength(Array("A1 APPEND x {12+}".utf8)) == 12)
        #expect(IMAPConnection.trailingLiteralLength(Array("* OK {geen}".utf8)) == nil)
    }

    @Test func mutf7() {
        #expect(ModifiedUTF7.decode("Verzonden &AOk-l&AOk-ments") == "Verzonden éléments")
        #expect(ModifiedUTF7.decode("Tom &- Jerry") == "Tom & Jerry")
        #expect(ModifiedUTF7.encode("Verzonden éléments") == "Verzonden &AOk-l&AOk-ments")
        #expect(ModifiedUTF7.encode("Tom & Jerry") == "Tom &- Jerry")
        #expect(ModifiedUTF7.decode(ModifiedUTF7.encode("日本語 📅")) == "日本語 📅")
    }

    @Test func headerHints() throws {
        var t = IMAPTokenizer(Array("(UID 5 BODY[HEADER.FIELDS (REFERENCES LIST-ID)] {85}\r\nReferences: <a@x> <b@x>\r\nList-Id: Nieuws <n.x.nl>\r\nAuto-Submitted: auto-generated\r\n\r\n)".utf8))
        let items = try #require(try t.readValue().asList)
        var attrs: [String: IMAPValue] = [:]
        var i = 0
        while i + 1 < items.count { attrs[items[i].asString!.uppercased()] = items[i + 1]; i += 2 }
        var s = MessageSummary(mailbox: "INBOX", uid: 5, subject: "", from: [], to: [], cc: [], date: Date(), flags: [], size: 0, messageID: nil, inReplyTo: nil, preview: nil, hasAttachments: false)
        IMAPClient.applyHints(&s, attributes: attrs)
        #expect(s.references == ["<a@x>", "<b@x>"])
        #expect(s.isMailingList)
        #expect(s.isAutomated)
    }

    @Test func uidSet() {
        #expect(IMAPClient.uidSet([7, 1, 2, 3, 9, 10]) == "1:3,7,9:10")
        #expect(IMAPClient.uidSet([5]) == "5")
    }

    @Test func rollen() {
        #expect(IMAPClient.role(for: "INBOX", attributes: []) == .inbox)
        #expect(IMAPClient.role(for: "Sent", attributes: ["\\Sent"]) == .sent)
        #expect(IMAPClient.role(for: "Verwijderde items", attributes: ["\\HasNoChildren"]) == .trash)
        #expect(IMAPClient.role(for: "Projecten", attributes: []) == nil)
    }

    @Test func bijlagenUitBodystructure() throws {
        var t = IMAPTokenizer(Array("((\"TEXT\" \"PLAIN\" (\"CHARSET\" \"utf-8\") NIL NIL \"7BIT\" 12 1 NIL NIL NIL)(\"APPLICATION\" \"PDF\" (\"NAME\" \"factuur.pdf\") NIL NIL \"BASE64\" 4000 NIL (\"ATTACHMENT\" (\"FILENAME\" \"factuur.pdf\")) NIL) \"MIXED\" (\"BOUNDARY\" \"x\") NIL NIL)".utf8))
        #expect(IMAPClient.hasAttachments(try t.readValue()))
        var t2 = IMAPTokenizer(Array("((\"TEXT\" \"PLAIN\" (\"CHARSET\" \"utf-8\") NIL NIL \"7BIT\" 12 1 NIL NIL NIL)(\"TEXT\" \"HTML\" (\"CHARSET\" \"utf-8\") NIL NIL \"7BIT\" 40 1 NIL NIL NIL) \"ALTERNATIVE\" (\"BOUNDARY\" \"y\") NIL NIL)".utf8))
        #expect(!IMAPClient.hasAttachments(try t2.readValue()))
    }

    static func fakeServer(_ line: String) -> String? {
        let parts = line.split(separator: " ", maxSplits: 2).map(String.init)
        guard parts.count >= 2 else { return nil }
        let tag = parts[0]
        let cmd = parts[1].uppercased()
        switch cmd {
        case "LOGIN":
            return "\(tag) OK [CAPABILITY IMAP4rev1 IDLE MOVE UIDPLUS SPECIAL-USE] Ingelogd\r\n"
        case "LIST":
            return "* LIST (\\HasNoChildren) \"/\" \"INBOX\"\r\n* LIST (\\HasNoChildren \\Sent) \"/\" \"Sent\"\r\n* LIST (\\HasNoChildren \\Trash) \"/\" \"Trash\"\r\n* LIST (\\HasNoChildren) \"/\" \"Klanten/Acme\"\r\n\(tag) OK LIST klaar\r\n"
        case "SELECT":
            return "* 2 EXISTS\r\n* OK [UIDVALIDITY 77] ok\r\n* OK [UIDNEXT 13] ok\r\n\(tag) OK [READ-WRITE] SELECT klaar\r\n"
        case "FETCH":
            let body = "Subject: Hoi\r\n\r\nTekst"
            return "* 1 FETCH (UID 11 FLAGS (\\Seen) INTERNALDATE \"19-Dec-2026 10:00:00 +0100\" RFC822.SIZE 900 ENVELOPE (\"Sat, 19 Dec 2026 10:00:00 +0100\" \"=?UTF-8?Q?Caf=C3=A9?=\" ((\"Jan\" NIL \"jan\" \"x.nl\")) ((\"Jan\" NIL \"jan\" \"x.nl\")) NIL ((NIL NIL \"thijs\" \"datawijs.nl\")) NIL NIL NIL \"<a@x.nl>\") BODYSTRUCTURE (\"TEXT\" \"PLAIN\" (\"CHARSET\" \"utf-8\") NIL NIL \"7BIT\" 5 1 NIL NIL NIL))\r\n* 2 FETCH (UID 12 FLAGS () ENVELOPE (\"Sat, 19 Dec 2026 11:00:00 +0100\" \"Tweede\" ((NIL NIL \"piet\" \"y.nl\")) NIL NIL NIL NIL NIL NIL NIL) BODYSTRUCTURE (\"TEXT\" \"PLAIN\" NIL NIL NIL \"7BIT\" 5 1 NIL NIL NIL))\r\n\(tag) OK FETCH klaar\r\n"
        case "UID":
            let sub = parts.count > 2 ? parts[2].uppercased() : ""
            if sub.hasPrefix("FETCH 11 (UID BODY.PEEK[])") {
                let body = "Subject: Hoi\r\n\r\nTekst"
                return "* 1 FETCH (UID 11 BODY[] {\(body.utf8.count)}\r\n\(body))\r\n\(tag) OK klaar\r\n"
            }
            if sub.hasPrefix("STORE") || sub.hasPrefix("MOVE") { return "\(tag) OK klaar\r\n" }
            return "\(tag) BAD onbekend\r\n"
        case "LOGOUT":
            return "* BYE tot ziens\r\n\(tag) OK LOGOUT klaar\r\n"
        default:
            return "\(tag) BAD onbekend commando\r\n"
        }
    }

    final class FakeConnector: Connector, @unchecked Sendable {
        let stream: ScriptedStream
        init(_ s: ScriptedStream) { stream = s }
        func connect(to endpoint: Endpoint) async throws -> ByteStream { stream }
    }

    @Test func submappenOnderHunOuder() {
        func box(_ p: String, _ r: MailboxRole? = nil) -> Mailbox { Mailbox(path: p, delimiter: "/", attributes: [], role: r) }
        let boxes = IMAPClient.sorted([
            box("Outbox"), box("Trash", .trash), box("INBOX/knowledge bank"), box("Archief", .archive),
            box("INBOX", .inbox), box("Archief/2025"), box("INBOX/LinkedIn"), box("Klanten"),
        ])
        #expect(boxes.map(\.path) == ["INBOX", "INBOX/knowledge bank", "INBOX/LinkedIn", "Archief", "Archief/2025",
                                      "Trash", "Klanten", "Outbox"])
    }

    @Test func clientTegenNepServer() async throws {
        let stream = ScriptedStream(greeting: "* OK [CAPABILITY IMAP4rev1 LITERAL+ AUTH=PLAIN] Dovecot klaar\r\n", respond: Self.fakeServer)
        let client = try await IMAPClient.connect(endpoint: Endpoint(host: "x", port: 993), credentials: MailCredentials(username: "thijs@datawijs.nl", password: "geheim \"1\""), connector: FakeConnector(stream))
        #expect(await client.connection.hasCapability("MOVE"))

        let boxes = try await client.listMailboxes()
        #expect(boxes.map(\.path) == ["INBOX", "Sent", "Trash", "Klanten/Acme"])
        #expect(boxes[3].displayName == "Acme")
        #expect(boxes[3].depth == 1)

        let msgs = try await client.fetchRecent(mailbox: "INBOX", limit: 50)
        #expect(msgs.count == 2)
        #expect(msgs[0].uid == 12) // nieuwste eerst
        #expect(msgs[1].subject == "Café")
        #expect(msgs[1].from.first?.name == "Jan")
        #expect(msgs[1].to.first?.address == "thijs@datawijs.nl")
        #expect(msgs[1].isSeen)
        #expect(!msgs[0].isSeen)
        #expect(msgs[1].messageID == "<a@x.nl>")

        let raw = try await client.fetchRaw(mailbox: "INBOX", uid: 11)
        #expect(String(decoding: raw, as: UTF8.self) == "Subject: Hoi\r\n\r\nTekst")

        try await client.setFlags(mailbox: "INBOX", uids: [11, 12], add: true, flags: ["\\Seen"])
        try await client.move(mailbox: "INBOX", uids: [12], to: "Trash")
        await client.logout()

        let sent = stream.sent
        #expect(sent.contains { $0.hasSuffix("LOGIN \"thijs@datawijs.nl\" \"geheim \\\"1\\\"\"") })
        #expect(sent.contains { $0.hasSuffix("UID STORE 11:12 +FLAGS.SILENT (\\Seen)") })
        #expect(sent.contains { $0.hasSuffix("UID MOVE 12 \"Trash\"") })
        #expect(sent.contains { $0.hasSuffix("LIST \"\" \"*\" RETURN (SPECIAL-USE)") })
    }

    @Test func idleStoptBijNieuwBericht() async throws {
        let stream = ScriptedStream(greeting: "* OK [CAPABILITY IMAP4rev1 IDLE] klaar\r\n") { line in
            let parts = line.split(separator: " ").map(String.init)
            if line == "DONE" { return "L1 OK IDLE klaar\r\n" }
            if parts.count >= 2 && parts[1] == "IDLE" { return "+ idling\r\n* 3 EXISTS\r\n" }
            return nil
        }
        let conn = IMAPConnection(stream: stream)
        try await conn.open()
        let events = try await conn.idle(timeout: .seconds(5))
        #expect(events.contains(.exists(3)))
        #expect(stream.sent.last == "DONE")
    }

    @Test func idleStoptNaTimeout() async throws {
        let stream = ScriptedStream(greeting: "* OK [CAPABILITY IMAP4rev1 IDLE] klaar\r\n") { line in
            if line == "DONE" { return "L1 OK IDLE klaar\r\n" }
            if line.hasSuffix(" IDLE") { return "+ idling\r\n" }
            return nil
        }
        let conn = IMAPConnection(stream: stream)
        try await conn.open()
        let events = try await conn.idle(timeout: .milliseconds(200))
        #expect(events.isEmpty)
        #expect(stream.sent == ["L1 IDLE", "DONE"])
    }
}
