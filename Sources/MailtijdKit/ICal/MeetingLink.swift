import Foundation

/// Welke dienst een vergaderlink komt.
public enum MeetingService: String, Sendable {
    case teams, zoom, meet, webex, other
}

/// Een herkenbare vergaderlink.
public struct MeetingLink: Sendable, Equatable {
    public let url: URL
    public let service: MeetingService

    public init(url: URL, service: MeetingService) {
        self.url = url
        self.service = service
    }
}

public enum MeetingLinks {
    /// Zoekt de eerste vergaderlink in url, location en description (in die volgorde).
    /// Bekende diensten (Teams, Zoom, Meet, Webex) tellen in alle drie; in de locatie
    /// tellen ook https-links die op een vergadering lijken (/meet, /join, whereby.com).
    /// Gewone links, zoals een website in de beschrijving, tellen niet.
    public static func find(url: URL?, location: String?, description: String?) -> MeetingLink? {
        if let url, let link = known(url) { return link }
        if let location {
            for candidate in links(in: location) {
                if let link = known(candidate) { return link }
                if looksLikeMeeting(candidate) { return MeetingLink(url: candidate, service: .other) }
            }
        }
        if let description {
            for candidate in links(in: description) {
                if let link = known(candidate) { return link }
            }
        }
        return nil
    }

    /// Herkent de bekende diensten aan host en pad.
    static func known(_ url: URL) -> MeetingLink? {
        guard let host = url.host?.lowercased() else { return nil }
        let path = url.path.lowercased()
        if host == "teams.microsoft.com" && path.hasPrefix("/l/meetup-join") {
            return MeetingLink(url: url, service: .teams)
        }
        if host == "teams.live.com" && path.hasPrefix("/meet") {
            return MeetingLink(url: url, service: .teams)
        }
        if (host == "zoom.us" || host.hasSuffix(".zoom.us"))
            && (path.hasPrefix("/j/") || path.hasPrefix("/my/") || path.contains("/j/")) {
            return MeetingLink(url: url, service: .zoom)
        }
        if host == "meet.google.com", path.count > 1 {
            // meet.google.com/xxx-xxxx-xxx
            let delen = path.dropFirst().split(separator: "-")
            if delen.count == 3, delen.map(\.count) == [3, 4, 3],
               delen.allSatisfy({ $0.allSatisfy { $0.isLetter } }) {
                return MeetingLink(url: url, service: .meet)
            }
        }
        if host == "webex.com" || host.hasSuffix(".webex.com") {
            return MeetingLink(url: url, service: .webex)
        }
        return nil
    }

    /// Lijkt de link op een vergadering (alleen voor de locatie): /meet of /join in
    /// het pad, of whereby.com.
    static func looksLikeMeeting(_ url: URL) -> Bool {
        guard let host = url.host?.lowercased() else { return false }
        let path = url.path.lowercased()
        return path.hasPrefix("/meet") || path.hasPrefix("/join")
            || path.contains("/meet/") || path.contains("/join/")
            || host == "whereby.com" || host.hasSuffix(".whereby.com")
    }

    /// Alle http(s)-links in een stuk tekst, zonder afsluitende leestekens.
    /// Teams-links bevatten %7b…%7d; die blijven intact (alleen letterlijke
    /// leestekens aan het eind gaan eraf).
    static func links(in text: String) -> [URL] {
        guard let regex = try? NSRegularExpression(pattern: "https?://[^\\s<>\"]+", options: [.caseInsensitive]) else { return [] }
        let ns = text as NSString
        return regex.matches(in: text, range: NSRange(location: 0, length: ns.length)).compactMap { m in
            var s = ns.substring(with: m.range)
            while let last = s.last, ".,;:!?)']}\u{201D}".contains(last) { s.removeLast() }
            return URL(string: s)
        }
    }
}
