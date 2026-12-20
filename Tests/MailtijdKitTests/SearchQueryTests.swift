import Foundation
import Testing
@testable import MailtijdKit

@Suite("Zoekoperatoren")
struct SearchQueryTests {
    var cal: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "Europe/Amsterdam")!
        return c
    }()
    var now: Date { cal.date(from: DateComponents(year: 2026, month: 12, day: 19, hour: 10))! }
    func day(_ y: Int, _ m: Int, _ d: Int) -> Date { cal.date(from: DateComponents(year: y, month: m, day: d))! }

    func text(_ parts: [IMAPCommandPart]) -> String {
        parts.map { p -> String in
            switch p {
            case .text(let t): return t
            case .literal(let b): return "{" + String(decoding: b, as: UTF8.self) + "}"
            }
        }.joined()
    }

    @Test func operatoren() {
        let q = SearchQuery.parse("van:jan aan:\"Piet de Vries\" offerte \"nieuwe versie\" heeft:bijlage is:ongelezen", now: now, calendar: cal)
        #expect(q.from == ["jan"])
        #expect(q.to == ["Piet de Vries"])
        #expect(q.text == ["offerte", "nieuwe versie"])
        #expect(q.hasAttachment)
        #expect(q.unread == true)
    }

    @Test func engelsEnHoofdletters() {
        let q = SearchQuery.parse("FROM:a@b.nl Subject:planning is:READ is:starred has:attachment", now: now, calendar: cal)
        #expect(q.from == ["a@b.nl"])
        #expect(q.subject == ["planning"])
        #expect(q.unread == false)
        #expect(q.flagged == true)
        #expect(q.hasAttachment)
    }

    @Test func datums() {
        let q = SearchQuery.parse("na:2026-12-01 voor:vandaag", now: now, calendar: cal)
        #expect(q.since == day(2026, 12, 1))
        #expect(q.before == day(2026, 12, 19))
        #expect(SearchQuery.parse("since:gisteren", now: now, calendar: cal).since == day(2026, 12, 18))
    }

    @Test func onbekendEnLeeg() {
        let q = SearchQuery.parse("foo:bar van: ", now: now, calendar: cal)
        #expect(q.text == ["foo:bar"])
        #expect(q.from.isEmpty)
        #expect(SearchQuery.parse("   ", now: now, calendar: cal).isEmpty)
    }

    @Test func imap() {
        let q = SearchQuery.parse("van:jan onderwerp:\"plan B\" is:ongelezen is:gemarkeerd na:2026-12-01 voor:2026-12-19 café", now: now, calendar: cal)
        #expect(text(q.imapCriteria(calendar: cal)) == "FROM \"jan\" SUBJECT \"plan B\" TEXT {café} UNSEEN FLAGGED SINCE 1-Dec-2026 BEFORE 19-Dec-2026")
        #expect(text(SearchQuery().imapCriteria(calendar: cal)) == "ALL")
        #expect(text(SearchQuery.parse("is:gelezen", now: now, calendar: cal).imapCriteria(calendar: cal)) == "SEEN")
    }

    @Test func lokaalFilter() {
        var m = MessageSummary(mailbox: "INBOX", uid: 1, subject: "Offerte Q1", from: [EmailAddress(name: "Jan Jansen", address: "jan@klant.nl")], to: [EmailAddress(address: "thijs@datawijs.nl")], cc: [], date: day(2026, 12, 10), flags: [], size: 1, messageID: nil, inReplyTo: nil, preview: "zie de nieuwe versie", hasAttachments: true)
        #expect(SearchQuery.parse("van:jansen heeft:bijlage nieuwe", now: now, calendar: cal).matches(m))
        #expect(SearchQuery.parse("aan:datawijs is:ongelezen", now: now, calendar: cal).matches(m))
        #expect(!SearchQuery.parse("is:gelezen", now: now, calendar: cal).matches(m))
        #expect(!SearchQuery.parse("na:2026-12-11", now: now, calendar: cal).matches(m))
        #expect(SearchQuery.parse("voor:2026-12-11", now: now, calendar: cal).matches(m))
        m.hasAttachments = false
        #expect(!SearchQuery.parse("has:attachment", now: now, calendar: cal).matches(m))
        #expect(!SearchQuery.parse("onderwerp:factuur", now: now, calendar: cal).matches(m))
    }
}
