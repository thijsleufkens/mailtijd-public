import Foundation
import Testing
@testable import MailtijdKit

@Suite("Verzendwachtrij")
@MainActor
struct SendQueueTests {
    final class Box { var sent: [String] = []; var disk: [QueuedMail] = []; var error: Error? }
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    func mail(_ subject: String, in seconds: TimeInterval = 0, immediate: Bool = true) -> QueuedMail {
        QueuedMail(sendAt: t0.addingTimeInterval(seconds), subject: subject, to: ["a@b.nl"], recipients: ["a@b.nl"], raw: Data("x".utf8), immediate: immediate)
    }

    func queue(_ box: Box, items: [QueuedMail] = []) -> SendQueue {
        SendQueue(items: items, save: { box.disk = $0; return true }, deliver: { item in
            try await Task.sleep(for: .milliseconds(5))
            if let e = box.error { throw e }
            box.sent.append(item.subject)
        })
    }

    @Test func tweedeMailInBedenktijdVerdringtDeEersteNiet() async {
        let box = Box(), q = queue(box)
        q.add(mail("een", in: 8))
        q.add(mail("twee", in: 10))
        await q.flush(now: t0.addingTimeInterval(8))
        #expect(box.sent == ["een"])
        await q.flush(now: t0.addingTimeInterval(10))
        #expect(box.sent == ["een", "twee"])
        #expect(box.disk.isEmpty)
    }

    /// In Uitgaand staat wat ingepland is of mislukte, niet elke mail in zijn bedenktijd.
    @Test func uitgaandToontIngeplandEnMislukt() async {
        let box = Box(), q = queue(box)
        q.add(mail("bedenktijd", in: 60))
        q.add(mail("ingepland", in: 3600, immediate: false))
        q.add(mail("mislukt"))
        #expect(q.items.filter(\.isWaiting).map(\.subject) == ["ingepland"])
        box.error = SMTPError.authenticationFailed("nee")
        await q.flush(now: t0)
        #expect(q.items.filter(\.isWaiting).map(\.subject) == ["mislukt", "ingepland"])
    }

    @Test func gelijktijdigVersturenGaatEenKeer() async {
        let box = Box(), q = queue(box)
        q.add(mail("een"))
        async let a: Void = q.flush(now: t0)
        async let b: Void = q.flush(now: t0)
        _ = await (a, b)
        #expect(box.sent == ["een"])
    }

    @Test func terughalenKanTotHetOnderwegIs() async {
        let box = Box(), q = queue(box)
        let een = mail("een"), twee = mail("twee", in: 60)
        q.add(een); q.add(twee)
        async let busy: Void = q.flush(now: t0)
        while q.items.first(where: { $0.id == een.id })?.attemptedAt == nil { await Task.yield() }
        #expect(q.remove(een.id) == nil)
        #expect(q.remove(twee.id)?.subject == "twee")
        await busy
        #expect(box.sent == ["een"])
    }

    /// App gestopt in de bedenktijd: na herstart alsnog versturen.
    @Test func overleeftHerstart() async {
        let box = Box()
        queue(box).add(mail("een", in: 8))
        let q = queue(box, items: box.disk)
        await q.flush(now: t0.addingTimeInterval(3600))
        #expect(box.sent == ["een"])
    }

    /// App gestopt tijdens het versturen: niet vanzelf nog een keer.
    @Test func gestoptTijdensVersturenWachtOpGebruiker() async {
        let box = Box()
        var item = mail("een")
        item.attemptedAt = t0
        let q = queue(box, items: [item])
        await q.flush(now: t0.addingTimeInterval(60), skipUndo: true)
        #expect(box.sent.isEmpty)
        #expect(q.items.first?.isHeld == true)
        #expect(q.nextDue == nil)
        q.release(item.id, now: t0)
        await q.flush(now: t0)
        #expect(box.sent == ["een"])
    }

    @Test func tijdelijkeFoutProbeertLaterOpnieuw() async {
        let box = Box(), q = queue(box)
        q.add(mail("een"))
        box.error = NetError.connectFailed("geen netwerk")
        await q.flush(now: t0)
        #expect(q.items.first?.isHeld == false)
        #expect(q.nextDue == t0.addingTimeInterval(30))
        box.error = nil
        await q.flush(now: t0.addingTimeInterval(10))
        #expect(box.sent.isEmpty)
        await q.flush(now: t0.addingTimeInterval(30))
        #expect(box.sent == ["een"])
    }

    @Test func definitieveOfOnzekereFoutBlijftStaan() async {
        for e in [SMTPError.recipientRejected("a@b.nl", "onbekend"), .deliveryUncertain, .unexpectedReply(code: 554, text: "nee")] {
            let box = Box(), q = queue(box)
            q.add(mail("een"))
            box.error = e
            await q.flush(now: t0)
            #expect(q.items.first?.isHeld == true)
            #expect(q.items.first?.problem != nil)
        }
        #expect(!SendQueue.isPermanent(SMTPError.unexpectedReply(code: 451, text: "later")))
    }

    @Test func afsluitenVerstuurtBedenktijdMaarNietIngepland() async {
        let box = Box(), q = queue(box)
        q.add(mail("gewoon", in: 8))
        q.add(mail("morgen", in: 86400, immediate: false))
        await q.flush(now: t0, skipUndo: true)
        #expect(box.sent == ["gewoon"])
        #expect(q.items.map(\.subject) == ["morgen"])
    }

    @Test func leestWachtrijVanOudeVersie() throws {
        let json = #"[{"id":"5B1C2F0E-0000-4000-8000-000000000001","sendAt":800000000,"subject":"x","to":["a@b.nl"],"recipients":["a@b.nl"],"raw":"eA=="}]"#
        let items = try JSONDecoder().decode([QueuedMail].self, from: Data(json.utf8))
        #expect(items.first?.isImmediate == false)
        #expect(items.first?.isHeld == false)
    }

    /// Valt de verbinding weg ná de inhoud, dan is het onzeker; ervoor gewoon een netwerkfout.
    @Test func smtpMeldtOnzekereAflevering() async {
        for (cutAt, uncertain) in [("Subject", true), ("DATA", false)] {
            let stream = ScriptedStream(greeting: "220 hoi\r\n") { line in
                if line.hasPrefix("EHLO") { return "250 ok\r\n" }
                if line.hasPrefix("AUTH") { return "235 ok\r\n" }
                if line.hasPrefix("MAIL") || line.hasPrefix("RCPT") { return "250 ok\r\n" }
                if line == "DATA" { return cutAt == "DATA" ? "" : "354 ga door\r\n" }
                return line == "." ? "" : nil
            }
            do {
                try await SMTPClient.send(message: Array("Subject: x\r\n\r\nhoi".utf8), from: "a@b.nl", recipients: ["c@d.nl"], endpoint: Endpoint(host: "s", port: 465), credentials: MailCredentials(username: "a", password: "b"), connector: IMAPTests.FakeConnector(stream))
                Issue.record("had moeten mislukken")
            } catch {
                #expect((error as? SMTPError == .deliveryUncertain) == uncertain)
            }
        }
    }
}
