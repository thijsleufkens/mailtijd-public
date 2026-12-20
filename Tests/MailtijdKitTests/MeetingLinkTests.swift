import Foundation
import Testing
@testable import MailtijdKit

@Suite("Vergaderlinks")
struct MeetingLinkTests {
    /// Lange Teams-link zoals die in uitnodigingen staat, met %7b…%7d.
    let teams = "https://teams.microsoft.com/l/meetup-join/19%3ameeting_ABC123%40thread.v2/0?context=%7b%22Tid%22%3a%22xyz%22%7d"

    @Test func teamsInDescription() {
        let link = MeetingLinks.find(url: nil, location: nil, description: "Deelnemen: \(teams)")
        #expect(link?.service == .teams)
        // De URL blijft intact, inclusief de %7b…%7d.
        #expect(link?.url.absoluteString == teams)
    }

    @Test func zoomInLocation() {
        let link = MeetingLinks.find(url: nil, location: "Zoom: https://us02web.zoom.us/j/81234567890?pwd=abc", description: nil)
        #expect(link?.service == .zoom)
        #expect(link?.url.host == "us02web.zoom.us")
    }

    @Test func meetInURL() {
        let url = URL(string: "https://meet.google.com/abc-defg-hij")!
        let link = MeetingLinks.find(url: url, location: nil, description: nil)
        #expect(link?.service == .meet)
        #expect(link?.url == url)
    }

    @Test func gewoneWebsiteTeltNiet() {
        #expect(MeetingLinks.find(url: nil, location: nil, description: "Zie https://www.example.com/nieuws voor details") == nil)
        #expect(MeetingLinks.find(url: nil, location: "Kantoor, https://www.example.com", description: nil) == nil)
    }

    @Test func urlGaatVoorDescription() {
        let meet = URL(string: "https://meet.google.com/abc-defg-hij")!
        let link = MeetingLinks.find(url: meet, location: nil, description: "Of via \(teams)")
        #expect(link?.service == .meet)
        #expect(link?.url == meet)
    }

    @Test func webexEnTeamsLiveEnZoomMy() {
        #expect(MeetingLinks.find(url: nil, location: "https://datawijs.webex.com/meet/jan", description: nil)?.service == .webex)
        #expect(MeetingLinks.find(url: nil, location: nil, description: "https://teams.live.com/meet/9512345678")?.service == .teams)
        #expect(MeetingLinks.find(url: nil, location: "https://zoom.us/my/datawijs", description: nil)?.service == .zoom)
    }

    @Test func andereVergaderlinkInLocation() {
        // Lijkt op een vergadering: whereby of /meet in het pad.
        #expect(MeetingLinks.find(url: nil, location: "https://whereby.com/datawijs", description: nil)?.service == .other)
        #expect(MeetingLinks.find(url: nil, location: "https://video.example.com/meet/abc123", description: nil)?.service == .other)
        // Dezelfde link in de beschrijving telt niet (daar staan vaak gewone links).
        #expect(MeetingLinks.find(url: nil, location: nil, description: "https://whereby.com/datawijs") == nil)
    }

    @Test func afsluitendeLeestekensErAf() {
        let link = MeetingLinks.find(url: nil, location: nil, description: "Join: \(teams).")
        #expect(link?.service == .teams)
        #expect(link?.url.absoluteString == teams)
        // Een link tussen haakjes in de locatie.
        let zoom = MeetingLinks.find(url: nil, location: "(https://zoom.us/j/123456789)", description: nil)
        #expect(zoom?.service == .zoom)
        #expect(zoom?.url.absoluteString == "https://zoom.us/j/123456789")
    }

    @Test func geenLinkGeenVergadering() {
        #expect(MeetingLinks.find(url: nil, location: "Kamer 3", description: "Gewone notities") == nil)
        #expect(MeetingLinks.find(url: URL(string: "https://meet.google.com/geen-geldige-code"), location: nil, description: nil) == nil)
    }
}
