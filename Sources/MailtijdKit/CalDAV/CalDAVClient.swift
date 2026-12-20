import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public struct HTTPResult: Sendable {
    public var status: Int
    public var headers: [String: String]
    public var body: Data

    public func header(_ name: String) -> String? {
        headers.first { $0.key.caseInsensitiveCompare(name) == .orderedSame }?.value
    }
}

/// HTTP-laag, vervangbaar in tests.
public protocol HTTPTransport: Sendable {
    func send(method: String, url: URL, headers: [String: String], body: Data?) async throws -> HTTPResult
}

/// URLSession-implementatie. Geen cookies, geen cache: elke aanvraag met Basic-auth.
public final class URLSessionTransport: HTTPTransport, @unchecked Sendable {
    private let session: URLSession

    public init() {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieAcceptPolicy = .never
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForRequest = 60
        session = URLSession(configuration: config)
    }

    public func send(method: String, url: URL, headers: [String: String], body: Data?) async throws -> HTTPResult {
        var req = URLRequest(url: url)
        req.httpMethod = method
        for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
        req.httpBody = body
        let (data, response) = try await session.data(for: req)
        guard let http = response as? HTTPURLResponse else { throw CalDAVError.badResponse(0) }
        var h: [String: String] = [:]
        for (k, v) in http.allHeaderFields { h[String(describing: k)] = String(describing: v) }
        return HTTPResult(status: http.statusCode, headers: h, body: data)
    }
}

public enum CalDAVError: Error, Equatable, Sendable {
    case badResponse(Int)
    case unauthorized
    case notFound
    case conflict            // ETag klopt niet meer: iemand anders wijzigde de afspraak
    case noCalendarHome
}

public struct RemoteCalendar: Sendable, Hashable, Codable, Identifiable {
    public var url: URL
    public var name: String
    public var colorHex: String?
    public var ctag: String?
    public var syncToken: String?
    public var readOnly: Bool

    public var id: String { url.absoluteString }
}

public struct RemoteEvent: Sendable, Hashable {
    public var url: URL
    public var etag: String?
    public var ics: String
}

/// CalDAV (RFC 4791) tegen Nextcloud / Soverin Suite.
public struct CalDAVClient: Sendable {
    public var baseURL: URL
    public var credentials: MailCredentials
    public var transport: HTTPTransport

    public init(baseURL: URL, credentials: MailCredentials, transport: HTTPTransport = URLSessionTransport()) {
        self.baseURL = baseURL
        self.credentials = credentials
        self.transport = transport
    }

    var authHeader: String {
        "Basic " + Data("\(credentials.username):\(credentials.password)".utf8).base64EncodedString()
    }

    func request(_ method: String, _ url: URL, depth: String? = nil, body: String? = nil, extra: [String: String] = [:]) async throws -> HTTPResult {
        var h = ["Authorization": authHeader, "User-Agent": "Mailtijd"]
        if let depth { h["Depth"] = depth }
        if body != nil { h["Content-Type"] = "application/xml; charset=utf-8" }
        for (k, v) in extra { h[k] = v }
        let r = try await transport.send(method: method, url: url, headers: h, body: body.map { Data($0.utf8) })
        if r.status == 401 || r.status == 403 { throw CalDAVError.unauthorized }
        return r
    }

    func resolve(_ href: String, relativeTo base: URL) -> URL {
        if let abs = URL(string: href), abs.scheme != nil { return abs }
        var comps = URLComponents(url: base, resolvingAgainstBaseURL: false)!
        comps.percentEncodedPath = href.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? href
        comps.query = nil
        return comps.url!
    }

    // MARK: - Ontdekken

    /// Zoekt de calendar-home-set: /.well-known/caldav → current-user-principal → calendar-home-set.
    public func discoverCalendarHome() async throws -> URL {
        let principalBody = """
        <?xml version="1.0" encoding="utf-8"?>
        <d:propfind xmlns:d="DAV:"><d:prop><d:current-user-principal/></d:prop></d:propfind>
        """
        var candidates = [baseURL]
        if let wk = URL(string: "/.well-known/caldav", relativeTo: baseURL)?.absoluteURL { candidates.append(wk) }
        if let nc = URL(string: "/remote.php/dav/", relativeTo: baseURL)?.absoluteURL { candidates.append(nc) }
        var principal: URL?
        for c in candidates {
            guard let r = try? await request("PROPFIND", c, depth: "0", body: principalBody), r.status == 207 else { continue }
            let href = MultiStatus.parse(r.body).first?.prop(DAVNamespace.dav, "current-user-principal")?.child(DAVNamespace.dav, "href")?.text
            if let href { principal = resolve(href, relativeTo: c); break }
        }
        guard let principal else { throw CalDAVError.noCalendarHome }
        let homeBody = """
        <?xml version="1.0" encoding="utf-8"?>
        <d:propfind xmlns:d="DAV:" xmlns:c="urn:ietf:params:xml:ns:caldav"><d:prop><c:calendar-home-set/></d:prop></d:propfind>
        """
        let r = try await request("PROPFIND", principal, depth: "0", body: homeBody)
        guard r.status == 207,
              let href = MultiStatus.parse(r.body).first?.prop(DAVNamespace.caldav, "calendar-home-set")?.child(DAVNamespace.dav, "href")?.text
        else { throw CalDAVError.noCalendarHome }
        return resolve(href, relativeTo: principal)
    }

    public func listCalendars(home: URL) async throws -> [RemoteCalendar] {
        let body = """
        <?xml version="1.0" encoding="utf-8"?>
        <d:propfind xmlns:d="DAV:" xmlns:c="urn:ietf:params:xml:ns:caldav" xmlns:cs="http://calendarserver.org/ns/" xmlns:a="http://apple.com/ns/ical/">
          <d:prop>
            <d:resourcetype/><d:displayname/><a:calendar-color/><cs:getctag/><d:sync-token/>
            <c:supported-calendar-component-set/><d:current-user-privilege-set/>
          </d:prop>
        </d:propfind>
        """
        let r = try await request("PROPFIND", home, depth: "1", body: body)
        guard r.status == 207 else { throw CalDAVError.badResponse(r.status) }
        return MultiStatus.parse(r.body).compactMap { resp in
            guard resp.prop(DAVNamespace.dav, "resourcetype")?.child(DAVNamespace.caldav, "calendar") != nil else { return nil }
            let comps = resp.prop(DAVNamespace.caldav, "supported-calendar-component-set")?
                .children(DAVNamespace.caldav, "comp").compactMap { $0.attributes["name"]?.uppercased() } ?? ["VEVENT"]
            guard comps.contains("VEVENT") else { return nil }
            let privileges = resp.prop(DAVNamespace.dav, "current-user-privilege-set")?.children(DAVNamespace.dav, "privilege").flatMap { $0.children.map(\.name) } ?? ["write"]
            let url = resolve(resp.href, relativeTo: home)
            let name = resp.prop(DAVNamespace.dav, "displayname")?.text.nilIfEmpty ?? url.lastPathComponent
            return RemoteCalendar(
                url: url,
                name: name,
                colorHex: resp.prop(DAVNamespace.apple, "calendar-color")?.text.nilIfEmpty,
                ctag: resp.prop(DAVNamespace.calendarServer, "getctag")?.text,
                syncToken: resp.prop(DAVNamespace.dav, "sync-token")?.text,
                readOnly: !(privileges.contains("write") || privileges.contains("write-content") || privileges.contains("all"))
            )
        }
    }

    // MARK: - Afspraken

    static func utcStamp(_ d: Date) -> String {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        let c = cal.dateComponents([.year, .month, .day, .hour, .minute, .second], from: d)
        return String(format: "%04d%02d%02dT%02d%02d%02dZ", c.year!, c.month!, c.day!, c.hour!, c.minute!, c.second!)
    }

    /// Alle afspraken (masters + uitzonderingen) die het venster raken. Herhalende
    /// afspraken komen als één object; uitbreiden doet EventExpander.
    public func events(in calendar: URL, from: Date, to: Date) async throws -> [RemoteEvent] {
        let body = """
        <?xml version="1.0" encoding="utf-8"?>
        <c:calendar-query xmlns:d="DAV:" xmlns:c="urn:ietf:params:xml:ns:caldav">
          <d:prop><d:getetag/><c:calendar-data/></d:prop>
          <c:filter><c:comp-filter name="VCALENDAR"><c:comp-filter name="VEVENT">
            <c:time-range start="\(Self.utcStamp(from))" end="\(Self.utcStamp(to))"/>
          </c:comp-filter></c:comp-filter></c:filter>
        </c:calendar-query>
        """
        let r = try await request("REPORT", calendar, depth: "1", body: body)
        guard r.status == 207 else { throw CalDAVError.badResponse(r.status) }
        return MultiStatus.parse(r.body).compactMap { resp in
            guard let ics = resp.prop(DAVNamespace.caldav, "calendar-data")?.text, !ics.isEmpty else { return nil }
            return RemoteEvent(url: resolve(resp.href, relativeTo: calendar), etag: resp.prop(DAVNamespace.dav, "getetag")?.text, ics: ics)
        }
    }

    /// Nieuw (etag nil → If-None-Match: *) of wijzigen (If-Match: etag). Geeft de nieuwe ETag.
    @discardableResult
    public func put(_ ics: String, at url: URL, etag: String?) async throws -> String? {
        var h = ["Content-Type": "text/calendar; charset=utf-8"]
        if let etag { h["If-Match"] = etag } else { h["If-None-Match"] = "*" }
        let r = try await transport.send(method: "PUT", url: url, headers: h.merging(["Authorization": authHeader, "User-Agent": "Mailtijd"]) { a, _ in a }, body: Data(ics.utf8))
        switch r.status {
        case 200, 201, 204: return r.header("ETag")
        case 401, 403: throw CalDAVError.unauthorized
        case 412: throw CalDAVError.conflict
        default: throw CalDAVError.badResponse(r.status)
        }
    }

    /// Eén agenda-object ophalen, zoals de server het nu bewaart (bv. met SCHEDULE-STATUS).
    public func get(at url: URL) async throws -> String? {
        let r = try await request("GET", url)
        switch r.status {
        case 200: return String(decoding: r.body, as: UTF8.self)
        case 404: return nil
        case 401, 403: throw CalDAVError.unauthorized
        default: throw CalDAVError.badResponse(r.status)
        }
    }

    public func delete(at url: URL, etag: String?) async throws {
        let r = try await request("DELETE", url, extra: etag.map { ["If-Match": $0] } ?? [:])
        switch r.status {
        case 200, 204, 404: return
        case 412: throw CalDAVError.conflict
        default: throw CalDAVError.badResponse(r.status)
        }
    }

    /// Plek voor een nieuwe afspraak in een agenda.
    public static func newEventURL(in calendar: URL, uid: String) -> URL {
        calendar.appendingPathComponent(uid + ".ics")
    }
}
