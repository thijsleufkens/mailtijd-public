import Foundation

/// Brengt de lokale lijst van één map gelijk met de server.
public enum MailboxSync {
    public struct Result: Sendable {
        public var messages: [MessageSummary]
        /// Aantal berichten op de server (kan meer zijn dan er geladen is).
        public var serverCount: Int
        public var unread: Int
        public var uidValidity: UInt32
        /// De server heeft de map opnieuw genummerd: alles wat onder een oude UID bewaard is,
        /// hoort mogelijk bij een ander bericht en moet weg.
        public var renumbered: Bool
    }

    /// Is de map opnieuw genummerd sinds `known`? Onbekend (eerste keer, of een server die
    /// niets meldt) telt als nee.
    public static func isRenumbered(known: UInt32?, now: UInt32) -> Bool {
        guard let known, known != 0, now != 0 else { return false }
        return known != now
    }

    /// Mappen tot `fullLoadLimit` berichten worden helemaal geladen; van grotere alleen het
    /// nieuwste deel en wat er al was.
    public static func refresh(mailbox: String, current: [MessageSummary], knownValidity: UInt32?,
                               fullLoadLimit: Int, session: IMAPSession) async throws -> Result {
        let validity = try await session.run { try await $0.select(mailbox) }.uidValidity
        let renumbered = isRenumbered(known: knownValidity, now: validity)
        let current = renumbered ? [] : current

        var list: [MessageSummary]
        if let maxUID = current.map(\.uid).max(), let minUID = current.map(\.uid).min(), current.count >= 20 {
            let newer = try await session.run { try await $0.fetchNewer(mailbox: mailbox, than: maxUID) }
            // Vlaggen en verwijderingen van wat we al hebben bijwerken.
            let flags = try await session.run { try await $0.fetchFlags(mailbox: mailbox, uids: minUID...maxUID) }
            list = newer + current.compactMap { m in
                guard let f = flags[m.uid] else { return nil }
                var copy = m
                copy.flags = f
                return copy
            }
        } else {
            list = try await session.run { try await $0.fetchRecent(mailbox: mailbox, limit: 150) }
        }

        let all = try await session.run { try await $0.allUIDs(mailbox: mailbox) }
        let onServer = Set(all)
        list.removeAll { !onServer.contains($0.uid) }
        let complete = all.count <= fullLoadLimit
        if complete {
            let have = Set(list.map(\.uid))
            let missing = all.filter { !have.contains($0) }
            for start in stride(from: 0, to: missing.count, by: 300) {
                let chunk = Array(missing[start..<min(start + 300, missing.count)])
                list += try await session.run { try await $0.fetchSummaries(mailbox: mailbox, uids: chunk) }
            }
        }
        list.sort { $0.date > $1.date }

        var unread = list.filter { !$0.isSeen }.count
        if !complete, let n = try? await session.run({ try await $0.unseenUIDs(mailbox: mailbox) }).count {
            unread = n // niet alles is geladen: het aantal ongelezen komt van de server
        }
        return Result(messages: list, serverCount: all.count, unread: unread, uidValidity: validity, renumbered: renumbered)
    }
}
