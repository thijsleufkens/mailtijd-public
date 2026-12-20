import Foundation
import MailtijdKit

extension MailStore {
    /// Haalt verzonden mail op die de agent als "wacht op antwoord" markeerde.
    func loadWaiting() async {
        guard let sent = mailbox(.sent)?.path else { waitingItems = []; return }
        do {
            let uids = try await session.run {
                try await $0.searchKeyword(mailbox: sent, with: AgentCategory.waitingKeyword, without: AgentCategory.waitingDoneKeyword)
            }
            let list = try await session.run { try await $0.fetchSummaries(mailbox: sent, uids: Array(uids.suffix(50))) }
            waitingItems = list.sorted { $0.date < $1.date }
        } catch {
            lastError = Self.describe(error)
        }
    }

    /// "Klaar": niet meer laten zien, en de agent zet het label niet opnieuw.
    func dismissWaiting(_ m: MessageSummary, done: Bool = true) async {
        do {
            try await session.run {
                try await $0.setFlags(mailbox: m.mailbox, uids: [m.uid], add: done, flags: [AgentCategory.waitingDoneKeyword])
            }
            if done {
                waitingItems.removeAll { $0.id == m.id }
                undo = ("Klaar: wacht op antwoord", { [weak self] in await self?.dismissWaiting(m, done: false) })
            } else {
                waitingItems = (waitingItems + [m]).sorted { $0.date < $1.date }
            }
        } catch {
            lastError = Self.describe(error)
        }
    }
}
