import Foundation
import Contacts
import MailtijdKit

/// E-mailadressen uit Apple Contacten (iCloud, Google, Exchange: alles wat het apparaat kent).
/// Alleen lezen, alleen op het apparaat.
@Observable
final class AppleContacts {
    private(set) var addresses: [EmailAddress] = []
    private(set) var denied = false
    private var loading = false

    func loadIfNeeded() {
        guard addresses.isEmpty, !loading, !denied else { return }
        loading = true
        Task.detached(priority: .utility) { [weak self] in
            let store = CNContactStore()
            let granted = (try? await store.requestAccess(for: .contacts)) ?? false
            guard granted else {
                await MainActor.run { self?.denied = true; self?.loading = false }
                return
            }
            let keys = [CNContactGivenNameKey, CNContactFamilyNameKey, CNContactOrganizationNameKey, CNContactEmailAddressesKey] as [CNKeyDescriptor]
            var found: [EmailAddress] = []
            var seen = Set<String>()
            try? store.enumerateContacts(with: CNContactFetchRequest(keysToFetch: keys)) { c, _ in
                let name = [c.givenName, c.familyName].filter { !$0.isEmpty }.joined(separator: " ")
                for e in c.emailAddresses {
                    let address = (e.value as String).trimmingCharacters(in: .whitespaces)
                    guard address.contains("@"), seen.insert(address.lowercased()).inserted else { continue }
                    found.append(EmailAddress(name: name.isEmpty ? (c.organizationName.isEmpty ? nil : c.organizationName) : name, address: address))
                }
            }
            await MainActor.run {
                self?.addresses = found
                self?.loading = false
            }
        }
    }
}

extension AppModel {
    /// Aanvullen bij het typen: wie je mailt eerst, dan je contacten. Op naam of adres.
    func addressSuggestions(for query: String, excluding: [String] = [], limit: Int = 6) -> [EmailAddress] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        guard q.count >= 2 else { return [] }
        contacts.loadIfNeeded()
        var seen = Set(excluding.map { $0.lowercased() })
        var out: [EmailAddress] = []
        for a in mail.knownAddresses + contacts.addresses {
            let key = a.address.lowercased()
            guard !seen.contains(key), !account.isMine(key) else { continue }
            guard key.contains(q) || (a.name?.lowercased().contains(q) ?? false) else { continue }
            seen.insert(key)
            // Een naam uit Contacten is vaak netter dan die uit een mailkop.
            if a.name == nil, let named = contacts.addresses.first(where: { $0.address.lowercased() == key && $0.name != nil }) {
                out.append(named)
            } else {
                out.append(a)
            }
            if out.count == limit { break }
        }
        return out
    }
}
