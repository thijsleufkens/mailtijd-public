import Foundation
import Testing
@testable import MailtijdKit

/// Kleine nep-mailserver met echte mappen: weet welke map open is en wat er waar gebeurt.
final class MailboxServer: Connector, @unchecked Sendable {
    private let lock = NSLock()
    private var boxes: [String: [Int]]
    private var validity: UInt32
    private var moves: [(box: String, uids: String)] = []
    private var connects = 0

    init(_ boxes: [String: [Int]], validity: UInt32 = 1) {
        self.boxes = boxes
        self.validity = validity
    }

    var moved: [(box: String, uids: String)] { lock.withLock { moves } }
    var connections: Int { lock.withLock { connects } }

    func connect(to endpoint: Endpoint) async throws -> ByteStream {
        lock.withLock { connects += 1 }
        try await Task.sleep(for: .milliseconds(2))
        let open = Open()
        return ScriptedStream(greeting: "* OK [CAPABILITY IMAP4rev1 MOVE] klaar\r\n") { [self] line in
            lock.withLock { reply(line, open) }
        }
    }

    private final class Open: @unchecked Sendable { var box = "" }

    private func reply(_ line: String, _ open: Open) -> String? {
        let p = line.split(separator: " ", maxSplits: 1).map(String.init)
        guard p.count == 2 else { return nil }
        let (tag, cmd) = (p[0], p[1])
        let ok = "\(tag) OK klaar\r\n"
        let uids = boxes[open.box] ?? []
        func fetch(_ list: [Int]) -> String {
            list.map { "* \($0) FETCH (UID \($0) FLAGS () ENVELOPE (NIL \"\(open.box) \($0)\" NIL NIL NIL NIL NIL NIL NIL \"<\(validity).\($0)@x>\"))\r\n" }.joined() + ok
        }
        if cmd.hasPrefix("SELECT ") {
            open.box = cmd.dropFirst(7).trimmingCharacters(in: ["\""])
            return "* \(boxes[open.box]?.count ?? 0) EXISTS\r\n* OK [UIDVALIDITY \(validity)] ok\r\n" + ok
        }
        if cmd.hasPrefix("UID MOVE ") {
            moves.append((open.box, String(cmd.split(separator: " ")[2])))
            return ok
        }
        if cmd.hasPrefix("UID SEARCH ALL") { return "* SEARCH \(uids.map(String.init).joined(separator: " "))\r\n" + ok }
        if cmd.hasPrefix("FETCH ") { return fetch(uids) }
        if cmd.hasPrefix("UID FETCH ") {
            let set = cmd.split(separator: " ")[2]
            let wanted = set.split(separator: ",").flatMap { part -> [Int] in
                let b = part.split(separator: ":").map { Int($0) ?? Int.max }
                return uids.filter { $0 >= b[0] && $0 <= (b.count > 1 ? b[1] : b[0]) }
            }
            return fetch(wanted)
        }
        return ok
    }
}

@Suite("Sessie en synchronisatie")
struct SessionTests {
    func session(_ server: MailboxServer) -> IMAPSession {
        IMAPSession(connector: server) { (Endpoint(host: "x", port: 993), MailCredentials(username: "a", password: "b")) }
    }

    /// Archiveren terwijl een andere taak Verzonden leest mag nooit in Verzonden terechtkomen.
    @Test func actieBlijftInZijnEigenMap() async throws {
        for _ in 0..<200 {
            let server = MailboxServer(["INBOX": [5], "Verzonden": [5]])
            let s = session(server)
            async let a: Void = s.run { try await $0.move(mailbox: "INBOX", uids: [5], to: "Archief") }
            async let b = s.run { try await $0.fetchRecent(mailbox: "Verzonden", limit: 300) }
            async let c = s.run { try await $0.fetchSummaries(mailbox: "Verzonden", uids: [5]) }
            _ = try await a
            let sent = try await (b, c)
            #expect(server.moved.map(\.box) == ["INBOX"])
            #expect(sent.0.map(\.subject) == ["Verzonden 5"])
            #expect(sent.1.map(\.subject) == ["Verzonden 5"])
        }
    }

    @Test func gelijktijdigeTakenDelenEenVerbinding() async throws {
        let server = MailboxServer(["INBOX": [1]])
        let s = session(server)
        async let a = s.run { try await $0.allUIDs(mailbox: "INBOX") }
        async let b = s.run { try await $0.allUIDs(mailbox: "INBOX") }
        _ = try await (a, b)
        #expect(server.connections == 1)
    }

    @Test func syncVultAanEnRuimtOp() async throws {
        let s = session(MailboxServer(["INBOX": Array(5...30)]))
        let old = (1...25).map { uid in
            MessageSummary(mailbox: "INBOX", uid: UInt32(uid), subject: "oud", from: [], to: [], cc: [], date: Date(), flags: ["\\Seen"], size: 0, messageID: nil, inReplyTo: nil, preview: nil, hasAttachments: false)
        }
        let r = try await MailboxSync.refresh(mailbox: "INBOX", current: old, knownValidity: 1, fullLoadLimit: 1000, session: s)
        #expect(!r.renumbered)
        #expect(Set(r.messages.map(\.uid)) == Set(5...30))
        #expect(r.messages.first { $0.uid == 10 }?.subject == "oud") // hergebruikt, niet opnieuw gehaald
        #expect(r.unread == 26) // vlaggen komen van de server
    }

    /// Na hernummeren mag niets van de oude lijst blijven staan, ook niet bij gelijke UID's.
    @Test func hernummerdeMapBegintOpnieuw() async throws {
        let s = session(MailboxServer(["INBOX": Array(1...25)], validity: 2))
        let old = (1...25).map { uid in
            MessageSummary(mailbox: "INBOX", uid: UInt32(uid), subject: "oud", from: [], to: [], cc: [], date: Date(), flags: [], size: 0, messageID: nil, inReplyTo: nil, preview: nil, hasAttachments: false)
        }
        let r = try await MailboxSync.refresh(mailbox: "INBOX", current: old, knownValidity: 1, fullLoadLimit: 1000, session: s)
        #expect(r.renumbered)
        #expect(r.uidValidity == 2)
        #expect(r.messages.count == 25)
        #expect(!r.messages.contains { $0.subject == "oud" })
        #expect(!MailboxSync.isRenumbered(known: nil, now: 2))
    }
}
