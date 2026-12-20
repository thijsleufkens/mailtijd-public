import Foundation

/// Hoe je je voor een lijstmail afmeldt, uit List-Unsubscribe (RFC 2369) en
/// List-Unsubscribe-Post (RFC 8058).
///
/// Voorkeur: één klik zonder browser (`oneClick`), dan een afmeldmail (`mailto`),
/// en anders alleen een webpagina (`web`) die de gebruiker zelf afmaakt.
public enum Unsubscribe: Equatable, Sendable {
    /// HTTPS-POST met `List-Unsubscribe=One-Click`; de afzender belooft dat dit genoeg is.
    case oneClick(URL)
    /// Een mail naar dit adres meldt je af.
    case mailto(address: String, subject: String, body: String)
    /// Alleen een webpagina; daar moet de gebruiker zelf nog iets doen.
    case web(URL)

    /// Kan zonder browser, vanuit de app zelf.
    public var isAutomatic: Bool {
        if case .web = self { return false }
        return true
    }

    /// Korte uitleg voor de gebruiker, bijvoorbeeld in een bevestiging.
    public var explanation: String {
        switch self {
        case .oneClick(let url): "Afmelden via \(url.host() ?? "de afzender"), zonder browser."
        case .mailto(let address, _, _): "Stuurt een afmeldmail naar \(address)."
        case .web(let url): "Opent de afmeldpagina van \(url.host() ?? "de afzender") in je browser."
        }
    }

    public static func parse(listUnsubscribe: String?, listUnsubscribePost: String?) -> Unsubscribe? {
        guard let raw = listUnsubscribe else { return nil }
        // Waarden staan tussen <>, gescheiden door komma's; een komma kan ook in een URL staan,
        // dus eerst op de hoekhaken knippen.
        var candidates: [String] = []
        var rest = Substring(raw)
        while let open = rest.firstIndex(of: "<"), let close = rest[open...].firstIndex(of: ">") {
            candidates.append(rest[rest.index(after: open)..<close].trimmingCharacters(in: .whitespacesAndNewlines))
            rest = rest[rest.index(after: close)...]
        }
        if candidates.isEmpty {
            candidates = raw.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        }
        let https = candidates.compactMap { c -> URL? in
            guard c.lowercased().hasPrefix("https://"), let url = URL(string: c), url.host() != nil else { return nil }
            return url
        }.first
        let oneClick = (listUnsubscribePost ?? "")
            .replacingOccurrences(of: " ", with: "")
            .caseInsensitiveCompare("List-Unsubscribe=One-Click") == .orderedSame
        if let url = https, oneClick { return .oneClick(url) }
        if let mail = candidates.first(where: { $0.lowercased().hasPrefix("mailto:") }), let parsed = parseMailto(mail) {
            return parsed
        }
        if let url = https { return .web(url) }
        return nil
    }

    static func parseMailto(_ s: String) -> Unsubscribe? {
        guard let comps = URLComponents(string: s), comps.scheme?.lowercased() == "mailto" else { return nil }
        let address = comps.path.removingPercentEncoding ?? comps.path
        guard address.contains("@"), !address.contains(","), !address.contains(" ") else { return nil }
        let items = comps.queryItems ?? []
        func value(_ name: String) -> String? {
            items.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }?.value
        }
        return .mailto(address: address,
                       subject: value("subject").flatMap { $0.isEmpty ? nil : $0 } ?? "unsubscribe",
                       body: value("body") ?? "unsubscribe")
    }

    /// Het verzoek voor `oneClick` (RFC 8058): POST, form-encoded, zonder cookies.
    public static func oneClickRequest(_ url: URL) -> URLRequest {
        var r = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        r.httpMethod = "POST"
        r.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        r.httpBody = Data("List-Unsubscribe=One-Click".utf8)
        r.httpShouldHandleCookies = false
        return r
    }
}
