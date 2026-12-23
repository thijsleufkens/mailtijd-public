import Foundation
import Testing
@testable import MailtijdKit

/// De bewaker moet zichzelf herstellen: een verbinding die de slaapstand niet overleefde, blijft
/// vaak open lijken terwijl er nooit meer iets komt.
@Suite("Inbox bewaken", .timeLimit(.minutes(1)))
struct InboxWatcherTests {
    /// Geeft per verbinding de volgende nep-server; de laatste blijft.
    final class Servers: Connector, @unchecked Sendable {
        private let lock = NSLock()
        private var makers: [@Sendable () -> ScriptedStream]
        private var made: [ScriptedStream] = []
        init(_ makers: [@Sendable () -> ScriptedStream]) { self.makers = makers }
        var streams: [ScriptedStream] { lock.withLock { made } }
        func connect(to endpoint: Endpoint) async throws -> ByteStream {
            lock.withLock {
                let s = (makers.count > 1 ? makers.removeFirst() : makers[0])()
                made.append(s)
                return s
            }
        }
    }

    actor Counter {
        private(set) var n = 0
        func up() { n += 1 }
    }

    static let greeting = "* OK [CAPABILITY IMAP4rev1 IDLE] klaar\r\n"

    /// Een gewone server. `answersDone: false` = valt stil tijdens IDLE.
    static func server(answersDone: Bool = true) -> @Sendable () -> ScriptedStream {
        {
            let tag = Tag()
            return ScriptedStream(greeting: greeting) { line in
                if line == "DONE" { return answersDone ? "\(tag.value) OK klaar\r\n" : nil }
                let p = line.split(separator: " ").map(String.init)
                if p.count > 1, p[1] == "IDLE" { tag.value = p[0]; return "+ idling\r\n" }
                return "\(p[0]) OK klaar\r\n"
            }
        }
    }

    final class Tag: @unchecked Sendable { var value = "" }

    /// Draait de bewaker tot `ready` klopt (of 5 seconden om zijn).
    func watch(_ servers: Servers, idle: Duration, until ready: @Sendable (Int) -> Bool) async -> Int {
        let changes = Counter()
        let task = Task {
            await InboxWatcher.run(idleTimeout: idle, firstRetry: .milliseconds(10), connect: {
                try await IMAPClient.connect(endpoint: Endpoint(host: "x", port: 1), credentials: MailCredentials(username: "a", password: "b"),
                                             connector: servers, responseTimeout: .milliseconds(100))
            }, onChange: { await changes.up() })
        }
        let end = ContinuousClock.now + .seconds(5)
        while await !ready(changes.n), ContinuousClock.now < end { try? await Task.sleep(for: .milliseconds(5)) }
        task.cancel()
        return await changes.n
    }

    @Test func serverDieNietAntwoordtHoudtHemNietTegen() async {
        let stil: @Sendable () -> ScriptedStream = { ScriptedStream(greeting: "* O") { _ in nil } }
        let servers = Servers([stil, Self.server()])
        #expect(await watch(servers, idle: .seconds(10)) { $0 >= 1 } == 1)
        #expect(servers.streams.count == 2)
    }

    @Test func dodeVerbindingTijdensWachtenWordtVervangenEnIngehaald() async {
        let servers = Servers([Self.server(answersDone: false), Self.server()])
        // Eén keer bij de eerste verbinding, en opnieuw na het herstel.
        #expect(await watch(servers, idle: .milliseconds(100)) { $0 >= 2 } == 2)
        #expect(servers.streams.count == 2)
    }

    @Test func gewoonWachtenHoudtDeVerbinding() async throws {
        let servers = Servers([Self.server()])
        // Veel langer stil dan `responseTimeout`: tijdens IDLE mag dat.
        async let n = watch(servers, idle: .seconds(10)) { $0 >= 2 }
        try await Task.sleep(for: .milliseconds(400))
        servers.streams[0].push(Array("* 4 EXISTS\r\n".utf8))
        #expect(await n == 2)
        #expect(servers.streams.count == 1)
    }

    @Test func meldingVlakVoorIdleTeltMee() async throws {
        let stream = ScriptedStream(greeting: Self.greeting) { line in
            if line == "DONE" { return "L1 OK klaar\r\n" }
            return line.hasSuffix(" IDLE") ? "* 5 EXISTS\r\n+ idling\r\n" : nil
        }
        let conn = IMAPConnection(stream: stream)
        try await conn.open()
        #expect(try await conn.idle(timeout: .seconds(5)) == [.exists(5)])
    }

    @Test func commandoZonderAntwoordGeeftFout() async throws {
        let stream = ScriptedStream(greeting: Self.greeting) { _ in nil }
        let conn = IMAPConnection(stream: stream, responseTimeout: .milliseconds(50))
        try await conn.open()
        await #expect(throws: NetError.timeout) { try await conn.execute("NOOP") }
    }
}
