import Foundation
import Testing
@testable import MailtijdKit

@Suite("Gesprekken en inbox-indeling")
struct ThreadsTests {
    func m(_ uid: UInt32, _ subject: String, day: Double, id: String? = nil, inReplyTo: String? = nil, refs: [String] = [], from: String = "a@klant.nl", to: [String] = ["thijs@datawijs.nl"], cc: [String] = [], seen: Bool = true, flagged: Bool = false, list: Bool = false, auto: Bool = false) -> MessageSummary {
        var flags: Set<String> = seen ? ["\\Seen"] : []
        if flagged { flags.insert("\\Flagged") }
        var s = MessageSummary(mailbox: "INBOX", uid: uid, subject: subject, from: [EmailAddress(address: from)], to: to.map { EmailAddress(address: $0) }, cc: cc.map { EmailAddress(address: $0) }, date: Date(timeIntervalSince1970: 1_800_000_000 + day * 86400), flags: flags, size: 1, messageID: id, inReplyTo: inReplyTo, preview: nil, hasAttachments: false)
        s.references = refs
        s.isMailingList = list
        s.isAutomated = auto
        return s
    }

    @Test func onderwerpNormaliseren() {
        #expect(Threader.normalizedSubject("  RE: Fwd:  [EXTERN] Offerte   2027 ") == "offerte 2027")
        #expect(Threader.normalizedSubject("Antw: AW: WG: Re[2]: Doorst: FW: plan") == "plan")
        #expect(Threader.normalizedSubject("[EXTERNAL] Re: x") == "x")
        #expect(Threader.normalizedSubject("Reactie op voorstel") == "reactie op voorstel")
        #expect(Threader.normalizedSubject("") == "")
    }

    @Test func koppelenViaHeaders() {
        let a = m(1, "Offerte", day: 0, id: "<a>")
        let b = m(2, "Re: Offerte", day: 1, id: "<b>", inReplyTo: "<a>", refs: ["<a>"])
        let c = m(3, "Re: Offerte (aangepast)", day: 2, id: "<c>", inReplyTo: "<b>", refs: ["<a>", "<b>"])
        let los = m(4, "Iets anders", day: 3, id: "<d>")
        let t = Threader.threads([c, los, a, b])
        #expect(t.count == 2)
        #expect(t[0].messages.map(\.uid) == [4])          // nieuwste gesprek eerst
        #expect(t[1].messages.map(\.uid) == [1, 2, 3])    // oudste eerst binnen gesprek
        #expect(t[1].id == a.id)
        #expect(t[1].latest.uid == 3)
    }

    @Test func ontbrekendTussenbericht() {
        let b = m(2, "Re: x", day: 1, id: "<b>", refs: ["<a>"])
        let c = m(3, "Re: x", day: 2, id: "<c>", refs: ["<a>"])
        let t = Threader.threads([b, c])
        #expect(t.count == 1)
        #expect(t[0].messages.map(\.uid) == [2, 3])
    }

    @Test func onderwerpAlsTerugval() {
        let a = m(1, "Planning Q1", day: 0, id: "<a>")
        let b = m(2, "RE: Planning Q1", day: 5, id: "<z>")          // Outlook zonder headers
        let ver = m(3, "Re: Planning Q1", day: 60, id: "<y>")      // te lang geleden
        let t = Threader.threads([a, b, ver])
        #expect(t.count == 2)
        #expect(t.contains { $0.messages.map(\.uid) == [1, 2] })
        #expect(t.contains { $0.messages.map(\.uid) == [3] })
    }

    @Test func gelijkOnderwerpZonderVoorvoegselBlijftLos() {
        let a = m(1, "Factuur", day: 0, id: "<a>", from: "boek@x.nl")
        let b = m(2, "Factuur", day: 1, id: "<b>", from: "boek@x.nl")
        #expect(Threader.threads([a, b]).count == 2)
    }

    @Test func dubbelOpId() {
        let a = m(1, "x", day: 0, id: "<a>")
        #expect(Threader.threads([a, a]).first?.messages.count == 1)
    }

    @Test func gesprekEigenschappen() {
        let a = m(1, "x", day: 0, id: "<a>", from: "jan@x.nl", seen: false)
        let b = m(2, "Re: x", day: 1, id: "<b>", inReplyTo: "<a>", from: "thijs@datawijs.nl", flagged: true)
        let c = m(3, "Re: x", day: 2, id: "<c>", inReplyTo: "<b>", from: "JAN@x.nl", seen: false)
        let t = Threader.threads([a, b, c])[0]
        #expect(t.unreadCount == 2)
        #expect(t.isFlagged)
        #expect(t.participants.map(\.address) == ["jan@x.nl", "thijs@datawijs.nl"])
    }

    let me = "thijs@datawijs.nl"

    @Test func indelingOverrides() {
        let n = m(1, "x", day: 0, from: "Nieuws@Shop.nl", list: true)
        #expect(InboxClassifier.classify(n, myAddress: me, correspondents: [], overrides: ["nieuws@shop.nl": .important]) == .important)
        #expect(InboxClassifier.classify(m(2, "x", day: 0, from: "jan@shop.nl"), myAddress: me, correspondents: [], overrides: ["@shop.nl": .other]) == .other)
    }

    @Test func indelingSignalen() {
        #expect(InboxClassifier.classify(m(1, "x", day: 0, from: "news@x.nl", flagged: true, list: true), myAddress: me, correspondents: []) == .important)
        #expect(InboxClassifier.classify(m(1, "x", day: 0, from: "jan@x.nl", list: true), myAddress: me, correspondents: ["jan@x.nl"]) == .important)
        #expect(InboxClassifier.classify(m(1, "x", day: 0, from: "jan@x.nl", list: true), myAddress: me, correspondents: []) == .other)
        #expect(InboxClassifier.classify(m(1, "x", day: 0, from: "ci@x.nl", auto: true), myAddress: me, correspondents: []) == .other)
        #expect(InboxClassifier.classify(m(1, "x", day: 0, from: "No-Reply@bank.nl"), myAddress: me, correspondents: []) == .other)
        #expect(InboxClassifier.classify(m(1, "x", day: 0, from: "noreply-123@x.nl"), myAddress: me, correspondents: []) == .other)
        #expect(InboxClassifier.classify(m(1, "x", day: 0, from: "hallo@datawijs.nl", to: ["team@x.nl"]), myAddress: me, correspondents: []) == .important)
        #expect(InboxClassifier.classify(m(1, "x", day: 0, from: "klant@y.nl", to: ["Thijs@Datawijs.nl"]), myAddress: me, correspondents: []) == .important)
        #expect(InboxClassifier.classify(m(1, "x", day: 0, from: "klant@y.nl", to: ["team@y.nl"], cc: ["thijs@datawijs.nl"]), myAddress: me, correspondents: []) == .important)
        #expect(InboxClassifier.classify(m(1, "x", day: 0, from: "klant@y.nl", to: ["lijst@y.nl"]), myAddress: me, correspondents: []) == .other)
    }
}
