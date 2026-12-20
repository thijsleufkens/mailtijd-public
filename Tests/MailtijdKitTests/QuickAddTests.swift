import Foundation
import Testing
@testable import MailtijdKit

@Suite("Snel toevoegen")
struct QuickAddTests {
    var cal: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "Europe/Amsterdam")!
        c.firstWeekday = 2
        return c
    }()

    /// Zaterdag 19 december 2026, 10:15 Amsterdamse tijd.
    var now: Date { at(2026, 12, 19, 10, 15) }

    func at(_ y: Int, _ mo: Int, _ d: Int, _ h: Int = 0, _ mi: Int = 0) -> Date {
        cal.date(from: DateComponents(year: y, month: mo, day: d, hour: h, minute: mi))!
    }

    func p(_ s: String) -> QuickAddResult? { QuickAdd.parse(s, now: now, calendar: cal) }

    @Test func morgenMetTijdEnLocatie() throws {
        let r = try #require(p("lunch met Jan morgen 12:30 in Venlo"))
        #expect(r.title == "Lunch met Jan")
        #expect(r.start == at(2026, 12, 20, 12, 30))
        #expect(r.end == at(2026, 12, 20, 13, 30))
        #expect(!r.isAllDay)
        #expect(r.location == "Venlo")
    }

    @Test func weekdagVandaagTeltNiet() throws {
        let r = try #require(p("Overleg zaterdag 9u"))
        #expect(r.start == at(2026, 12, 26, 9))
        let d = try #require(p("di 14.30 klantgesprek"))
        #expect(d.title == "Klantgesprek")
        #expect(d.start == at(2026, 12, 22, 14, 30))
    }

    @Test func volgendeWeek() throws {
        let r = try #require(p("volgende week dinsdag review"))
        // week van 19 dec loopt ma 14 – zo 20, dus volgende week = 21–27
        #expect(r.start == at(2026, 12, 22))
        #expect(r.isAllDay)
        #expect(r.end == at(2026, 12, 23))
    }

    @Test func datumZonderJaarRoltDoor() throws {
        let r = try #require(p("Tandarts 3 feb. om 8:45"))
        #expect(r.start == at(2027, 2, 3, 8, 45))
        let z = try #require(p("Kerstborrel 23 december 16 uur"))
        #expect(z.start == at(2026, 12, 23, 16))
        let j = try #require(p("12 januari 2028 jubileum"))
        #expect(j.start == at(2028, 1, 12))
    }

    @Test func numeriekeDatums() throws {
        #expect(try #require(p("deadline 12-1")).start == at(2027, 1, 12))
        #expect(try #require(p("deadline 5/3")).start == at(2027, 3, 5))
        #expect(try #require(p("deadline 2027-04-01")).start == at(2027, 4, 1))
    }

    @Test func bereiken() throws {
        let a = try #require(p("workshop maandag 9-12"))
        #expect(a.start == at(2026, 12, 21, 9))
        #expect(a.end == at(2026, 12, 21, 12))
        let b = try #require(p("standup morgen van 9:30 tot 9:45"))
        #expect(b.start == at(2026, 12, 20, 9, 30))
        #expect(b.end == at(2026, 12, 20, 9, 45))
        let c = try #require(p("demo vrijdag 14:00 - 15:30"))
        #expect(c.end == at(2026, 12, 25, 15, 30))
    }

    @Test func duur() throws {
        #expect(try #require(p("bellen met Piet morgen 10u 30 min")).end == at(2026, 12, 20, 10, 30))
        #expect(try #require(p("training morgen 13:00 anderhalf uur")).end == at(2026, 12, 20, 14, 30))
        #expect(try #require(p("sync morgen 11 uur kwartier")).end == at(2026, 12, 20, 11, 15))
        #expect(try #require(p("sessie morgen 9:00 1,5 uur")).end == at(2026, 12, 20, 10, 30))
        let v = try #require(p("vakantie 28 december 3 dagen"))
        #expect(v.isAllDay)
        #expect(v.end == at(2026, 12, 31))
    }

    @Test func spreektaalTijden() throws {
        #expect(try #require(p("koffie morgen half drie")).start == at(2026, 12, 20, 14, 30))
        #expect(try #require(p("koffie morgen kwart over 2")).start == at(2026, 12, 20, 14, 15))
        #expect(try #require(p("koffie morgen kwart voor 3")).start == at(2026, 12, 20, 14, 45))
        #expect(try #require(p("hardlopen morgen 's ochtends 7 uur")).start == at(2026, 12, 20, 7))
        #expect(try #require(p("bellen morgen om 4")).start == at(2026, 12, 20, 16))
        #expect(try #require(p("eten morgen 's avonds 7:30")).start == at(2026, 12, 20, 19, 30))
    }

    @Test func zonderDatumIsVandaag() throws {
        let r = try #require(p("Focus-blok 15:00 2 uur"))
        #expect(r.start == at(2026, 12, 19, 15))
        #expect(r.end == at(2026, 12, 19, 17))
    }

    @Test func locatieMetBij() throws {
        let r = try #require(p("Overleg morgen 10:00 bij Acme BV"))
        #expect(r.location == "Acme BV")
        #expect(r.title == "Overleg")
        let at2 = try #require(p("Borrel vrijdag 17u @ De Klok"))
        #expect(at2.location == "De Klok")
    }

    @Test func ongeldig() {
        #expect(p("morgen 10:00") == nil)
        #expect(p("feest 31 februari") == nil)
        #expect(p("") == nil)
    }
}
