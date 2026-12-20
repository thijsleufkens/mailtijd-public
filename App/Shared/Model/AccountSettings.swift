import Foundation
import MailtijdKit

/// Zakelijk of privé. Mailtijd toont altijd één profiel tegelijk: geen gemengde inbox.
enum Profile: String, Codable, CaseIterable, Identifiable {
    case zakelijk, prive
    var id: String { rawValue }
    var title: String { self == .zakelijk ? "Zakelijk" : "Privé" }
    var icon: String { self == .zakelijk ? "briefcase" : "house" }
}

/// Accountgegevens zonder wachtwoorden (die staan in de sleutelhanger).
struct AccountSettings: Codable, Equatable, Identifiable {
    /// Het account van vóór de profielen houdt dit id, zodat cache en sleutelhanger blijven werken.
    static let firstID = "standaard"
    var id: String = AccountSettings.firstID
    /// Korte naam in de zijbalk, bv. "Datawijs" of "Nuath". Leeg = het mailadres.
    var name: String = ""
    var profile: Profile = .zakelijk
    /// Inlognaam voor IMAP/SMTP als die afwijkt van het mailadres.
    var loginName: String = ""
    var displayName: String = ""
    var email: String = ""
    var imapHost: String = "imap.soverin.net"
    var imapPort: Int = 993
    var smtpHost: String = "smtp.soverin.net"
    var smtpPort: Int = 465
    /// Soverin Suite (Nextcloud). Mailtijd zoekt de agenda's zelf op.
    var caldavURL: String = ""
    /// De LOGIN-code uit Soverin Suite (niet het mailadres).
    var caldavUsername: String = ""
    var signature: String = ""
    /// Agenda's die je niet wilt zien (op id/URL).
    var hiddenCalendars: Set<String> = []
    var loadRemoteImagesFrom: Set<String> = []
    var notifyNewMail: Bool = true
    /// "Altijd/nooit belangrijk" (voor Vandaag): afzenderadres of "@domein" → categorie.
    var categoryOverrides: [String: InboxCategory] = [:]
    /// Berichten als gesprekken groeperen.
    var conversations: Bool = true
    /// Seconden om verzenden ongedaan te maken (0 = direct).
    var undoSendSeconds: Int = 8
    var eventReminders: Bool = false
    /// Oude adressen die nog bij jou binnenkomen (bv. een alias). Je verstuurt altijd vanaf `email`.
    var otherAddresses: [String] = []
    /// Inbox-adres van de boekhouding (bv. Digiboox) waar facturen heen gaan. Leeg = uit.
    var bookkeepingAddress: String = ""
    /// Diensten voor vergaderlinks; de eerste is de standaard.
    var meetingProviders: [MeetingProvider] = MeetingProvider.defaults

    var isComplete: Bool { !email.isEmpty && !imapHost.isEmpty && !smtpHost.isEmpty }
    var title: String { name.isEmpty ? (email.isEmpty ? "Nieuw account" : email) : name }
    var login: String { loginName.isEmpty ? email : loginName }
    var hasCalendar: Bool { !caldavURL.isEmpty && !caldavUsername.isEmpty }

    var imapEndpoint: Endpoint { Endpoint(host: imapHost, port: imapPort, tls: !Self.plainLocalTestServer(imapHost)) }
    var smtpEndpoint: Endpoint { Endpoint(host: smtpHost, port: smtpPort, tls: !Self.plainLocalTestServer(smtpHost)) }

    /// Alleen in de ontwikkelbuild: zonder TLS naar een testserver op deze computer
    /// (Dovecot/Radicale uit scripts/integratie, voor screenshots met verzonnen mail).
    /// De echte app maakt altijd TLS-verbindingen.
    static func plainLocalTestServer(_ host: String) -> Bool {
        #if DEBUG
        return host == "127.0.0.1" || host == "localhost"
        #else
        return false
        #endif
    }
    func isMine(_ address: String) -> Bool {
        let a = address.lowercased()
        return a == email.lowercased() || otherAddresses.contains { $0.lowercased() == a }
    }

    var fromAddress: EmailAddress { EmailAddress(name: displayName.isEmpty ? nil : displayName, address: email) }

    private static let key = "mailtijd.account"

    init() {}

    /// Tolerant decoderen: velden die in een oudere versie ontbraken krijgen hun standaardwaarde.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = AccountSettings()
        id = (try? c.decode(String.self, forKey: .id)) ?? d.id
        name = (try? c.decode(String.self, forKey: .name)) ?? d.name
        profile = (try? c.decode(Profile.self, forKey: .profile)) ?? d.profile
        loginName = (try? c.decode(String.self, forKey: .loginName)) ?? d.loginName
        displayName = (try? c.decode(String.self, forKey: .displayName)) ?? d.displayName
        email = (try? c.decode(String.self, forKey: .email)) ?? d.email
        imapHost = (try? c.decode(String.self, forKey: .imapHost)) ?? d.imapHost
        imapPort = (try? c.decode(Int.self, forKey: .imapPort)) ?? d.imapPort
        smtpHost = (try? c.decode(String.self, forKey: .smtpHost)) ?? d.smtpHost
        smtpPort = (try? c.decode(Int.self, forKey: .smtpPort)) ?? d.smtpPort
        caldavURL = (try? c.decode(String.self, forKey: .caldavURL)) ?? d.caldavURL
        caldavUsername = (try? c.decode(String.self, forKey: .caldavUsername)) ?? d.caldavUsername
        signature = (try? c.decode(String.self, forKey: .signature)) ?? d.signature
        hiddenCalendars = (try? c.decode(Set<String>.self, forKey: .hiddenCalendars)) ?? d.hiddenCalendars
        loadRemoteImagesFrom = (try? c.decode(Set<String>.self, forKey: .loadRemoteImagesFrom)) ?? d.loadRemoteImagesFrom
        notifyNewMail = (try? c.decode(Bool.self, forKey: .notifyNewMail)) ?? d.notifyNewMail
        eventReminders = (try? c.decode(Bool.self, forKey: .eventReminders)) ?? d.eventReminders
        otherAddresses = (try? c.decode([String].self, forKey: .otherAddresses)) ?? d.otherAddresses
        bookkeepingAddress = (try? c.decode(String.self, forKey: .bookkeepingAddress)) ?? d.bookkeepingAddress
        meetingProviders = (try? c.decode([MeetingProvider].self, forKey: .meetingProviders)) ?? d.meetingProviders
        categoryOverrides = (try? c.decode([String: InboxCategory].self, forKey: .categoryOverrides)) ?? d.categoryOverrides
        conversations = (try? c.decode(Bool.self, forKey: .conversations)) ?? d.conversations
        undoSendSeconds = (try? c.decode(Int.self, forKey: .undoSendSeconds)) ?? d.undoSendSeconds
    }

    private static let listKey = "mailtijd.accounts"

    /// Alle accounts. De eerste keer wordt het losse account van vroeger het eerste in de lijst.
    static func loadAll() -> [AccountSettings] {
        if let data = UserDefaults.standard.data(forKey: listKey),
           let list = try? JSONDecoder().decode([AccountSettings].self, from: data), !list.isEmpty {
            return list
        }
        if let data = UserDefaults.standard.data(forKey: key),
           var s = try? JSONDecoder().decode(AccountSettings.self, from: data) {
            s.id = firstID
            if s.name.isEmpty { s.name = "Datawijs" }
            return [s]
        }
        return [AccountSettings()]
    }

    static func saveAll(_ list: [AccountSettings]) {
        if let data = try? JSONEncoder().encode(list) { UserDefaults.standard.set(data, forKey: listKey) }
    }
}
