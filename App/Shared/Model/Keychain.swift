import Foundation
import Security

/// App-wachtwoorden in de sleutelhanger. Alleen op dit apparaat (geen iCloud-sleutelhanger),
/// leesbaar na de eerste ontgrendeling zodat verversen op de achtergrond werkt.
nonisolated enum Keychain {
    enum Item: String {
        case mail = "mail"
        case calendar = "agenda"
    }

    private static let service = "nl.datawijs.mailtijd"

    /// Het eerste account houdt de oude sleutelnamen ("mail", "agenda"); andere krijgen hun id erachter.
    private static func key(_ item: Item, _ account: String) -> String {
        account == AccountSettings.firstID ? item.rawValue : "\(item.rawValue).\(account)"
    }

    static func password(_ item: Item, account: String) -> String? {
        let q: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key(item, account),
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    @discardableResult
    static func setPassword(_ value: String, for item: Item, account: String) -> Bool {
        let base: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key(item, account),
        ]
        SecItemDelete(base as CFDictionary)
        guard !value.isEmpty else { return true }
        var add = base
        add[kSecValueData as String] = Data(value.utf8)
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        add[kSecAttrSynchronizable as String] = false
        return SecItemAdd(add as CFDictionary, nil) == errSecSuccess
    }
}
