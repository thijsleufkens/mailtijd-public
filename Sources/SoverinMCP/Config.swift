import Foundation
import MailtijdKit
#if canImport(Glibc)
import Glibc
#endif
#if canImport(Security)
import Security
#endif

/// Accountgegevens zonder wachtwoorden, in ~/.config/soverin-mcp/config.json.
/// Wachtwoorden staan in de sleutelhanger (service nl.datawijs.soverin-mcp).
struct Config: Codable {
    var displayName: String = ""
    var email: String = ""
    var imapHost: String = "imap.soverin.net"
    var imapPort: Int = 993
    var smtpHost: String = "smtp.soverin.net"
    var smtpPort: Int = 465
    /// Bij Soverin: https://<naam>.suite.soverin.nl/remote.php/dav
    var caldavURL: String = ""
    /// De LOGIN-code uit Soverin Suite (niet het mailadres).
    var caldavUsername: String = ""
    /// Oude adressen die ook van jou zijn (bv. een alias).
    var otherAddresses: [String] = []
    /// Agenda (naam) voor nieuwe afspraken; leeg = de eerste beschrijfbare.
    var defaultCalendar: String = ""
    var signature: String = ""

    static var directory: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config/soverin-mcp")
    }
    static var file: URL { directory.appendingPathComponent("config.json") }

    static func load() -> Config? {
        guard let data = try? Data(contentsOf: file) else { return nil }
        return try? JSONDecoder().decode(Config.self, from: data)
    }

    func save() throws {
        try FileManager.default.createDirectory(at: Self.directory, withIntermediateDirectories: true)
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        try enc.encode(self).write(to: Self.file, options: .atomic)
    }

    var me: EmailAddress { EmailAddress(name: displayName.isEmpty ? nil : displayName, address: email) }

    func isMine(_ address: String) -> Bool {
        let a = address.lowercased()
        return a == email.lowercased() || otherAddresses.contains { $0.lowercased() == a }
    }

    var signatureBlock: String { signature.isEmpty ? "" : "\n\n-- \n" + signature }
}

enum Secrets {
    enum Item: String { case mail, agenda }
    static let service = "nl.datawijs.soverin-mcp"

    static func password(_ item: Item) -> String? {
        #if canImport(Security)
        let q: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: item.rawValue,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return nil }
        return String(data: data, encoding: .utf8)
        #else
        return ProcessInfo.processInfo.environment[item == .mail ? "SOVERIN_MAIL_PASSWORD" : "SOVERIN_AGENDA_PASSWORD"]
        #endif
    }

    @discardableResult
    static func setPassword(_ value: String, for item: Item) -> Bool {
        #if canImport(Security)
        let base: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: item.rawValue,
        ]
        SecItemDelete(base as CFDictionary)
        var add = base
        add[kSecValueData as String] = Data(value.utf8)
        add[kSecAttrLabel as String] = "Soverin (\(item == .mail ? "mail" : "agenda")) voor Claude"
        return SecItemAdd(add as CFDictionary, nil) == errSecSuccess
        #else
        return false
        #endif
    }
}

/// `soverin-mcp login`: vraagt de gegevens in de terminal. Wachtwoorden worden niet getoond
/// en gaan direct de sleutelhanger in.
enum Login {
    static func run() throws {
        var c = Config.load() ?? Config()
        func ask(_ q: String, _ current: String) -> String {
            print(current.isEmpty ? "\(q): " : "\(q) [\(current)]: ", terminator: "")
            let a = (readLine() ?? "").trimmingCharacters(in: .whitespaces)
            return a.isEmpty ? current : a
        }
        print("Soverin voor Claude instellen. Enter = waarde tussen haken houden.\n")
        c.email = ask("Mailadres (verzenden vanaf)", c.email.isEmpty ? "thijs@datawijs.nl" : c.email)
        c.displayName = ask("Naam", c.displayName.isEmpty ? "Thijs Leufkens" : c.displayName)
        let others = ask("Andere adressen van jou (komma's)", c.otherAddresses.joined(separator: ", "))
        c.otherAddresses = others.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        c.caldavUsername = ask("Gebruikersnaam Soverin Suite (de LOGIN-code)", c.caldavUsername)
        c.caldavURL = ask("CalDAV-adres", c.caldavURL)
        try c.save()
        if let mail = secret("Mailwachtwoord (Enter = bestaand houden)") {
            print(Secrets.setPassword(mail, for: .mail) ? "  opgeslagen in de sleutelhanger" : "  OPSLAAN MISLUKT")
        }
        if let cal = secret("Wachtwoord Soverin Suite (Enter = bestaand houden)") {
            print(Secrets.setPassword(cal, for: .agenda) ? "  opgeslagen in de sleutelhanger" : "  OPSLAAN MISLUKT")
        }
        print("\nKlaar. Controleer met: soverin-mcp check")
    }

    private static func secret(_ prompt: String) -> String? {
        guard let p = getpass(prompt + ": ") else { return nil }
        let s = String(cString: p)
        return s.isEmpty ? nil : s
    }
}
