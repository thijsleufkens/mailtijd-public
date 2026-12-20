import Foundation
import MailtijdKit

/// Een dienst voor vergaderlinks. Soverin Talk maakt echt een gesprek aan (via de Talk-API
/// van Soverin Suite); Jitsi maakt een willekeurige kamer op een server naar keuze; "Vaste link"
/// is een link die je zelf hergebruikt (bv. je Teams- of Zoom-vergaderruimte).
struct MeetingProvider: Codable, Hashable, Identifiable {
    enum Kind: String, Codable, CaseIterable {
        case soverinTalk, jitsi, fixed

        var label: String {
            switch self {
            case .soverinTalk: return "Soverin Talk"
            case .jitsi: return "Jitsi"
            case .fixed: return "Vaste link"
            }
        }
    }

    var id = UUID()
    var name: String
    var kind: Kind
    /// Jitsi: de server (standaard https://meet.jit.si). Vaste link: de link zelf.
    var url: String = ""

    static let defaults: [MeetingProvider] = [
        MeetingProvider(name: "Soverin Talk", kind: .soverinTalk),
        MeetingProvider(name: "Jitsi", kind: .jitsi, url: "https://meet.jit.si"),
    ]
}

enum MeetingLinkError: Error, CustomStringConvertible {
    case noSuite, unauthorized, badResponse(Int), badLink

    var description: String {
        switch self {
        case .noSuite: return "Er is geen Soverin Suite-adres ingesteld (Instellingen → Agenda)."
        case .unauthorized: return "Soverin Talk weigerde de inlog. Controleer de LOGIN-code en het app-wachtwoord van de agenda."
        case .badResponse(let c): return "Soverin Talk gaf fout \(c)."
        case .badLink: return "Deze vergaderlink is geen geldige https-link."
        }
    }
}

/// Maakt vergaderlinks aan (Talk-gesprek, Jitsi-kamer of vaste link). Het opzoeken van
/// een link in een afspraak doet MailtijdKit.MeetingLinks.find.
enum MeetingLinkFactory {
    static func create(_ p: MeetingProvider, title: String, account: AccountSettings) async throws -> URL {
        switch p.kind {
        case .fixed:
            guard let u = URL(string: p.url.trimmingCharacters(in: .whitespaces)), u.scheme == "https" else { throw MeetingLinkError.badLink }
            return u
        case .jitsi:
            let server = p.url.isEmpty ? "https://meet.jit.si" : p.url.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
            let letters = Array("abcdefghjkmnpqrstuvwxyz23456789")
            let room = "Datawijs-" + String((0..<12).map { _ in letters.randomElement()! })
            guard let u = URL(string: server + "/" + room), u.scheme == "https" else { throw MeetingLinkError.badLink }
            return u
        case .soverinTalk:
            return try await talkRoom(title: title, account: account)
        }
    }

    /// Openbaar Talk-gesprek (roomType 3), zodat gasten zonder account via de link mee kunnen doen.
    static func talkRoom(title: String, account: AccountSettings) async throws -> URL {
        guard let range = account.caldavURL.range(of: "/remote.php"),
              let base = URL(string: String(account.caldavURL[..<range.lowerBound])),
              let api = URL(string: base.absoluteString + "/ocs/v2.php/apps/spreed/api/v4/room"),
              !account.caldavUsername.isEmpty
        else { throw MeetingLinkError.noSuite }
        let password = Keychain.password(.calendar, account: account.id) ?? ""
        var req = URLRequest(url: api)
        req.httpMethod = "POST"
        req.setValue("true", forHTTPHeaderField: "OCS-APIRequest")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let auth = Data("\(account.caldavUsername):\(password)".utf8).base64EncodedString()
        req.setValue("Basic \(auth)", forHTTPHeaderField: "Authorization")
        let name = title.trimmingCharacters(in: .whitespaces).isEmpty ? "Overleg" : String(title.prefix(200))
        req.httpBody = try JSONSerialization.data(withJSONObject: ["roomType": 3, "roomName": name])
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieAcceptPolicy = .never
        let (data, response) = try await URLSession(configuration: config).data(for: req)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 || status == 201 else {
            throw status == 401 || status == 403 ? MeetingLinkError.unauthorized : MeetingLinkError.badResponse(status)
        }
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let ocs = json["ocs"] as? [String: Any], let d = ocs["data"] as? [String: Any],
              let token = d["token"] as? String,
              let url = URL(string: base.absoluteString + "/call/" + token)
        else { throw MeetingLinkError.badResponse(status) }
        return url
    }
}

extension CalendarEvent {
    /// De vergaderlink voor knoppen en meldingen: eerst de herkende dienst
    /// (MeetingLinks.find), anders wat conferenceURL al vond (bv. een eigen
    /// Talk- of Jitsi-link in het URL-veld).
    var meetingLink: MeetingLink? {
        MeetingLinks.find(url: url, location: location, description: notes)
        ?? conferenceURL.map { MeetingLink(url: $0, service: .other) }
    }
}

extension MeetingService {
    /// Naam op de knop ("Deelnemen aan Teams"); nil = gewone "Deelnemen"-knop.
    var knopNaam: String? {
        switch self {
        case .teams: "Teams"
        case .zoom: "Zoom"
        case .meet: "Meet"
        case .webex: "Webex"
        case .other: nil
        }
    }
}
