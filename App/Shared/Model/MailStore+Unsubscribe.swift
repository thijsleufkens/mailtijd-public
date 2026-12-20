import Foundation
import MailtijdKit

/// Afmelden voor nieuwsbrieven. Alleen op een klik van de gebruiker; de agent doet dit nooit.
extension MailStore {
    enum UnsubscribeError: LocalizedError {
        case refused(Int)
        case notAutomatic

        var errorDescription: String? {
            switch self {
            case .refused(let code): "De afzender weigerde het afmelden (HTTP \(code)). Probeer de link in het bericht."
            case .notAutomatic: "Afmelden kan hier alleen via de webpagina."
            }
        }
    }

    /// Afzenders waarvoor je je via Mailtijd hebt afgemeld (kleine letters).
    var unsubscribedSenders: Set<String> {
        Set(UserDefaults.standard.stringArray(forKey: key("mailtijd.afgemeld")) ?? [])
    }

    func isUnsubscribed(_ m: MessageSummary) -> Bool {
        guard let a = m.from.first?.address.lowercased() else { return false }
        return unsubscribedSenders.contains(a)
    }

    /// Haalt de afmeldheaders op voor lijstmails die in de cache staan van vóór Mailtijd ze
    /// bewaarde. Daarna staat er altijd iets (desnoods ""), zodat dit maar één keer gebeurt.
    func loadUnsubscribeHeaders(_ items: [MessageSummary]) async {
        let todo = items.filter { $0.isMailingList && $0.listUnsubscribe == nil }
        for (mailbox, group) in Dictionary(grouping: todo, by: \.mailbox) {
            guard let fresh = try? await session.run({ try await $0.fetchSummaries(mailbox: mailbox, uids: group.map(\.uid)) }),
                  var list = messages[mailbox] else { continue }
            let byUID = Dictionary(fresh.map { ($0.uid, $0) }, uniquingKeysWith: { a, _ in a })
            for i in list.indices where group.contains(where: { $0.uid == list[i].uid }) {
                list[i].listUnsubscribe = byUID[list[i].uid]?.listUnsubscribe ?? ""
                list[i].listUnsubscribePost = byUID[list[i].uid]?.listUnsubscribePost
            }
            messages[mailbox] = list
            cache.saveList(list, mailbox: mailbox)
        }
    }

    /// Meldt af via één klik (HTTPS-POST) of een afmeldmail. Een webpagina opent de view zelf.
    func unsubscribe(_ m: MessageSummary) async throws {
        guard let u = m.unsubscribe else { throw UnsubscribeError.notAutomatic }
        switch u {
        case .oneClick(let url):
            let (_, response) = try await URLSession.shared.data(for: Unsubscribe.oneClickRequest(url))
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard (200..<300).contains(code) else { throw UnsubscribeError.refused(code) }
        case .mailto(let address, let subject, let body):
            let acc = account()
            let from = EmailAddress(name: acc.displayName.isEmpty ? nil : acc.displayName, address: acc.email)
            try await send(OutgoingMessage(from: from, to: [EmailAddress(name: nil, address: address)], subject: subject, body: body))
        case .web:
            throw UnsubscribeError.notAutomatic
        }
        if let a = m.from.first?.address.lowercased() {
            UserDefaults.standard.set(Array(unsubscribedSenders.union([a])).sorted(), forKey: key("mailtijd.afgemeld"))
        }
    }
}
