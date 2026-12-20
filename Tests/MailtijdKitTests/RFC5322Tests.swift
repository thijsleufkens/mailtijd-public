import Foundation
import Testing
@testable import MailtijdKit

@Suite("RFC 5322 adressen en datums")
struct RFC5322Tests {
    @Test func kaalAdres() {
        #expect(AddressParser.parseList("jan@voorbeeld.nl") == [EmailAddress(address: "jan@voorbeeld.nl")])
    }

    @Test func naamEnHoekhaken() {
        #expect(AddressParser.parseList("Jan Jansen <jan@voorbeeld.nl>, piet@x.nl") == [
            EmailAddress(name: "Jan Jansen", address: "jan@voorbeeld.nl"),
            EmailAddress(address: "piet@x.nl"),
        ])
    }

    @Test func kommaBinnenAanhalingstekens() {
        #expect(AddressParser.parseList("\"Jansen, Jan\" <jan@voorbeeld.nl>, \"Ed \\\"Eddie\\\" B\" <ed@x.nl>") == [
            EmailAddress(name: "Jansen, Jan", address: "jan@voorbeeld.nl"),
            EmailAddress(name: "Ed \"Eddie\" B", address: "ed@x.nl"),
        ])
    }

    @Test func commentaarAlsNaam() {
        #expect(AddressParser.parseList("jan@voorbeeld.nl (Jan Jansen)") == [EmailAddress(name: "Jan Jansen", address: "jan@voorbeeld.nl")])
    }

    @Test func commentaarNaastNaamGenegeerd() {
        #expect(AddressParser.parseList("Jan (werk) <jan@voorbeeld.nl>") == [EmailAddress(name: "Jan", address: "jan@voorbeeld.nl")])
    }

    @Test func groepen() {
        #expect(AddressParser.parseList("Team: a@x.nl, B <b@x.nl>;, c@y.nl") == [
            EmailAddress(address: "a@x.nl"),
            EmailAddress(name: "B", address: "b@x.nl"),
            EmailAddress(address: "c@y.nl"),
        ])
        #expect(AddressParser.parseList("undisclosed-recipients:;").isEmpty)
    }

    @Test func legeElementenEnRommel() {
        #expect(AddressParser.parseList(" a@x.nl ,, geen-adres, <b@x.nl> ") == [
            EmailAddress(address: "a@x.nl"),
            EmailAddress(address: "b@x.nl"),
        ])
        #expect(AddressParser.parseList("").isEmpty)
    }

    private func utc(_ y: Int, _ mo: Int, _ d: Int, _ h: Int, _ mi: Int, _ s: Int) -> Date {
        var c = DateComponents()
        c.year = y; c.month = mo; c.day = d; c.hour = h; c.minute = mi; c.second = s
        c.timeZone = TimeZone(identifier: "UTC")
        return Calendar(identifier: .gregorian).date(from: c)!
    }

    @Test func datumVolledig() {
        #expect(MailDate.parse("Tue, 3 Dec 2026 10:05:00 +0100") == utc(2026, 12, 3, 9, 5, 0))
    }

    @Test func datumZonderDagEnSeconden() {
        #expect(MailDate.parse("3 dec 2026 10:05 -0230") == utc(2026, 12, 3, 12, 35, 0))
    }

    @Test func datumMetCommentaarEnOudeZone() {
        #expect(MailDate.parse("Fri, 01 Jan 2027 00:00:00 +0000 (UTC)") == utc(2027, 1, 1, 0, 0, 0))
        #expect(MailDate.parse("Fri, 01 Jan 2027 00:00:00 EST") == utc(2027, 1, 1, 5, 0, 0))
        #expect(MailDate.parse("Fri, 01 Jan 2027 00:00:00 GMT") == utc(2027, 1, 1, 0, 0, 0))
    }

    @Test func datumTweecijferigJaar() {
        #expect(MailDate.parse("1 Jan 99 12:00:00 +0000") == utc(1999, 1, 1, 12, 0, 0))
        #expect(MailDate.parse("1 Jan 07 12:00:00 +0000") == utc(2007, 1, 1, 12, 0, 0))
    }

    @Test func datumOngeldig() {
        #expect(MailDate.parse("gisteren") == nil)
        #expect(MailDate.parse("32 Foo 2026 10:00 +0000") == nil)
    }

    @Test func internalDate() {
        #expect(MailDate.parseInternalDate("17-Jul-1996 02:44:25 -0700") == utc(1996, 7, 17, 9, 44, 25))
        #expect(MailDate.parseInternalDate(" 7-Jul-1996 02:44:25 +0000") == utc(1996, 7, 7, 2, 44, 25))
    }

    @Test func opmaak() {
        let d = utc(2026, 12, 19, 13, 3, 9)
        #expect(MailDate.format(d, timeZone: TimeZone(secondsFromGMT: 3600)!) == "Sat, 19 Dec 2026 14:03:09 +0100")
        #expect(MailDate.format(utc(2027, 7, 4, 22, 0, 0), timeZone: TimeZone(secondsFromGMT: -5 * 3600)!) == "Sun, 4 Jul 2027 17:00:00 -0500")
    }
}
