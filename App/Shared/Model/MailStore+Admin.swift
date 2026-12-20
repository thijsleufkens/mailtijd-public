import Foundation
import MailtijdKit

/// Eén openstaande factuur: mail met $MT_admin die nog niet geboekt is.
struct AdminItem: Identifiable {
    /// Account waar het bericht staat (id).
    let account: String
    /// Map (pad) waarin het bericht staat: inbox of archief.
    let mailbox: String
    var message: MessageSummary
    var id: String { account + "|" + message.id }
}

extension MailStore {
    /// Laadt alle mail met $MT_admin zonder $MT_geboekt uit de inbox en het archief,
    /// nieuwste eerst. Roept de server aan; bij een fout staat die in `lastError`.
    func loadAdmin() async {
        guard account().isComplete else { return }
        adminLoading = true
        defer { adminLoading = false }
        do {
            var items: [AdminItem] = []
            for box in mailboxes where box.role == .inbox || box.role == .archive {
                let uids = try await session.run {
                    try await $0.searchKeyword(mailbox: box.path, with: AgentCategory.admin.keyword, without: AgentCategory.bookedKeyword)
                }
                for start in stride(from: 0, to: uids.count, by: 300) {
                    let chunk = Array(uids[start..<min(start + 300, uids.count)])
                    let summaries = try await session.run { try await $0.fetchSummaries(mailbox: box.path, uids: chunk) }
                    items.append(contentsOf: summaries.map { AdminItem(account: accountID, mailbox: box.path, message: $0) })
                }
            }
            adminItems = items.sorted { $0.message.date > $1.message.date }
            lastError = nil
        } catch {
            lastError = Self.describe(error)
        }
    }

    /// Zet $MT_geboekt op deze berichten (of haalt het weg bij `booked == false`) en
    /// werkt de lijst bij. Ongedaan maken doet hetzelfde met het omgekeerde.
    func setBooked(_ items: [AdminItem], booked: Bool) async {
        guard !items.isEmpty else { return }
        do {
            for (mailbox, group) in Dictionary(grouping: items, by: \.mailbox) {
                let uids = group.map { $0.message.uid }
                try await session.run {
                    try await $0.setFlags(mailbox: mailbox, uids: uids, add: booked, flags: [AgentCategory.bookedKeyword])
                }
                update(mailbox, uids) { m in
                    if booked {
                        m.flags.insert(AgentCategory.bookedKeyword)
                    } else {
                        m.flags = m.flags.filter { $0.caseInsensitiveCompare(AgentCategory.bookedKeyword) != .orderedSame }
                    }
                }
                cache.saveList(messages[mailbox] ?? [], mailbox: mailbox)
            }
            let ids = Set(items.map(\.id))
            if booked {
                adminItems.removeAll { ids.contains($0.id) }
            } else {
                var terug = items
                for i in terug.indices {
                    terug[i].message.flags = terug[i].message.flags.filter { $0.caseInsensitiveCompare(AgentCategory.bookedKeyword) != .orderedSame }
                }
                adminItems = (adminItems + terug).sorted { $0.message.date > $1.message.date }
            }
            let n = items.count
            undo = (n == 1 ? "1 geboekt" : "\(n) geboekt", { [weak self] in
                await self?.setBooked(items, booked: !booked)
            })
        } catch {
            lastError = Self.describe(error)
        }
    }

    /// Zet de agent-categorie van een bericht met de hand om (de agent laat gelabelde mail
    /// daarna met rust). Gaat het uit Administratie, dan verdwijnt het uit dat overzicht.
    func setCategory(_ message: MessageSummary, to category: AgentCategory, undoable: Bool = true) async {
        let old = AgentCategory.from(flags: message.flags)
        guard old != category else { return }
        let mailbox = message.mailbox
        let stale = message.flags.filter { flag in
            AgentCategory.allCases.contains { $0.keyword.caseInsensitiveCompare(flag) == .orderedSame }
        }
        do {
            if !stale.isEmpty {
                try await session.run { try await $0.setFlags(mailbox: mailbox, uids: [message.uid], add: false, flags: Array(stale)) }
            }
            try await session.run { try await $0.setFlags(mailbox: mailbox, uids: [message.uid], add: true, flags: [category.keyword, AgentCategory.manualKeyword]) }
            var changed = message
            changed.flags = message.flags.subtracting(stale).union([category.keyword, AgentCategory.manualKeyword])
            update(mailbox, [message.uid]) { $0.flags = changed.flags }
            cache.saveList(messages[mailbox] ?? [], mailbox: mailbox)
            if category == .admin {
                if !AgentCategory.isBooked(flags: changed.flags), !adminItems.contains(where: { $0.message.id == message.id }) {
                    adminItems = (adminItems + [AdminItem(account: accountID, mailbox: mailbox, message: changed)])
                        .sorted { $0.message.date > $1.message.date }
                }
            } else {
                adminItems.removeAll { $0.message.id == message.id }
            }
            if undoable, let old {
                undo = ("Categorie: \(category.title)", { [weak self] in
                    await self?.setCategory(changed, to: old, undoable: false)
                })
            }
        } catch {
            lastError = Self.describe(error)
        }
    }
}
