import Foundation

// TAAK VOOR WORKER: implementeer Threader.threads, Threader.normalizedSubject en
// InboxClassifier.classify. Signaturen en de structs niet wijzigen.

/// Een gesprek: berichten die bij elkaar horen (zoals Gmail en Outlook ze groeperen).
public struct MessageThread: Identifiable, Sendable, Hashable {
    public var id: String
    /// Oudste eerst.
    public var messages: [MessageSummary]

    public init(id: String, messages: [MessageSummary]) {
        self.id = id
        self.messages = messages
    }

    public var latest: MessageSummary { messages[messages.count - 1] }
    public var subject: String { messages.first(where: { !$0.subject.isEmpty })?.subject ?? "" }
    public var unreadCount: Int { messages.filter { !$0.isSeen }.count }
    public var isFlagged: Bool { messages.contains(where: \.isFlagged) }
    public var hasAttachments: Bool { messages.contains(where: \.hasAttachments) }
    /// Unieke afzenders in volgorde van eerste bericht.
    public var participants: [EmailAddress] {
        var seen = Set<String>()
        return messages.compactMap(\.from.first).filter { seen.insert($0.address.lowercased()).inserted }
    }
}

public enum Threader {
    private static let prefixPattern = #"(?i)^(\s*(re|fwd?|fw|antw|aw|wg|doorst)(\[\d+\])?\s*:\s*|\s*\[(external|extern)\]\s*)+"#

    private static func prefixRegex() -> NSRegularExpression? {
        try? NSRegularExpression(pattern: prefixPattern)
    }

    private static func hadPrefix(_ s: String) -> Bool {
        let range = NSRange(s.startIndex..., in: s)
        return prefixRegex()?.firstMatch(in: s, range: range) != nil
    }

    /// Onderwerp zonder herhaalde voorvoegsels ("Re:", "RE:", "Fwd:", "FW:", "Antw:", "AW:", "WG:",
    /// "Doorst:", "Re[2]:", ook met spaties ervoor), zonder "[EXTERNAL]"/"[EXTERN]" vooraan,
    /// witruimte samengevoegd, in kleine letters.
    /// Voorbeeld: "  RE: Fwd:  [EXTERN] Offerte   2027 " → "offerte 2027".
    public static func normalizedSubject(_ s: String) -> String {
        let range = NSRange(s.startIndex..., in: s)
        let stripped = {
            guard let m = prefixRegex()?.firstMatch(in: s, range: range) else { return s }
            var out = s
            out.removeSubrange(Range(m.range, in: s)!)  // voorvoegsel(s) aan de voorkant
            return out
        }()
        let words = stripped.split(whereSeparator: { $0.isWhitespace })
        return words.joined(separator: " ").lowercased()
    }

    /// Groepeert berichten tot gesprekken.
    /// 1. Koppel berichten via Message-ID ↔ In-Reply-To/References (union-find; ontbrekende
    ///    tussenberichten verbinden nog steeds: B en C die allebei <a> in References hebben
    ///    horen samen, ook als <a> zelf niet in de lijst zit).
    /// 2. Berichten die zo géén koppeling hebben, worden samengevoegd met een gesprek met
    ///    hetzelfde genormaliseerde onderwerp, maar alleen als het onderwerp niet leeg is,
    ///    het origineel een voorvoegsel had (dus "Re: x" sluit aan bij "x", maar twee losse
    ///    berichten "Factuur" niet bij elkaar) en het tijdsverschil met het dichtstbijzijnde
    ///    bericht in dat gesprek ≤ 30 dagen is.
    /// 3. Berichten binnen een gesprek: oudste eerst. Gesprekken: nieuwste `latest.date` eerst.
    /// 4. `id` = het `id` van het oudste bericht in het gesprek.
    /// Hetzelfde bericht (zelfde `id`) komt maar één keer voor.
    public static func threads(_ messages: [MessageSummary]) -> [MessageThread] {
        // Dedupliceer op bericht-id.
        var unique: [String: MessageSummary] = [:]
        for m in messages where unique[m.id] == nil {
            unique[m.id] = m
        }
        let msgs = Array(unique.values)

        // Union-find over bericht-ids en Message-ID's.
        var parent: [String: String] = [:]
        func ensure(_ x: String) {
            if parent[x] == nil { parent[x] = x }
        }
        func find(_ x: String) -> String {
            ensure(x)
            var root = x
            while parent[root]! != root { root = parent[root]! }
            var cur = x
            while parent[cur] != root {
                let next = parent[cur]!
                parent[cur] = root
                cur = next
            }
            return root
        }
        func union(_ a: String, _ b: String) {
            let ra = find(a), rb = find(b)
            if ra != rb { parent[ra] = rb }
        }

        for m in msgs {
            ensure(m.id)
            if let mid = m.messageID, !mid.isEmpty { union(m.id, mid) }
            for ref in ([m.inReplyTo].compactMap { $0 } + m.references) where !ref.isEmpty {
                union(m.id, ref)
            }
        }

        // Groepeer berichten per component; enkelingen kunnen via onderwerp aanvullen.
        var components: [String: [MessageSummary]] = [:]
        for m in msgs {
            components[find(m.id), default: []].append(m)
        }

        struct Group {
            var messages: [MessageSummary]
            var normalized: String
        }
        var groups: [Group] = []
        var singles: [MessageSummary] = []
        for (_, comp) in components {
            let sorted = comp.sorted { $0.date < $1.date }
            if sorted.count >= 2 {
                groups.append(Group(messages: sorted, normalized: normalizedSubject(sorted[0].subject)))
            } else {
                singles.append(sorted[0])
            }
        }

        // Terugval via genormaliseerd onderwerp, alleen met voorvoegsel en binnen 30 dagen.
        let thirtyDays = 30.0 * 86400
        for m in singles.sorted(by: { $0.date < $1.date }) {
            let norm = normalizedSubject(m.subject)
            var best: Int? = nil
            var bestDiff = TimeInterval.greatestFiniteMagnitude
            if !norm.isEmpty && hadPrefix(m.subject) {
                for (i, g) in groups.enumerated() where g.normalized == norm {
                    let diff = g.messages.map { abs($0.date.timeIntervalSince(m.date)) }.min() ?? .greatestFiniteMagnitude
                    if diff <= thirtyDays && diff < bestDiff {
                        best = i
                        bestDiff = diff
                    }
                }
            }
            if let i = best {
                groups[i].messages.append(m)
                groups[i].messages.sort { $0.date < $1.date }
            } else {
                groups.append(Group(messages: [m], normalized: norm))
            }
        }

        let threads = groups.map { MessageThread(id: $0.messages.first!.id, messages: $0.messages) }
        return threads.sorted { $0.latest.date > $1.latest.date }
    }
}

/// Gesplitste inbox, zoals Outlooks Focused Inbox en Gmails Primair/Promoties.
public enum InboxCategory: String, Sendable, Codable, CaseIterable {
    case important   // "Belangrijk"
    case other       // "Overig"
}

public enum InboxClassifier {
    /// Bepaalt de categorie. Regels in volgorde (eerste die past wint):
    /// 1. `overrides` op exact afzenderadres (kleine letters), dan op "@domein" (kleine letters).
    /// 2. Gemarkeerd (`isFlagged`) → important.
    /// 3. Afzender staat in `correspondents` (adressen waar ik eerder naar mailde, kleine letters) → important.
    /// 4. `isMailingList` of `isAutomated` → other.
    /// 5. Lokaal deel van de afzender (vóór @, kleine letters) is of begint met een van:
    ///    "noreply", "no-reply", "donotreply", "do-not-reply", "notifications", "notification",
    ///    "newsletter", "nieuwsbrief", "marketing", "mailer-daemon", "bounce" → other.
    /// 6. Afzender heeft hetzelfde domein als `myAddress` (collega) → important.
    /// 7. Ik sta zelf in `to` (niet alleen cc) → important.
    /// 8. Anders → other als ik in geen enkel to/cc sta (bcc/lijst), anders important.
    /// Adresvergelijkingen hoofdletterongevoelig. Geen afzender → other.
    private static let autoSenders = ["noreply", "no-reply", "donotreply", "do-not-reply", "notifications", "notification", "newsletter", "nieuwsbrief", "marketing", "mailer-daemon", "bounce"]

    public static func classify(_ m: MessageSummary, myAddress: String, correspondents: Set<String>, overrides: [String: InboxCategory] = [:]) -> InboxCategory {
        guard let from = m.from.first?.address.lowercased(), !from.isEmpty else { return .other }

        // 1. Overrides: exact adres, dan @domein.
        if let cat = overrides[from] { return cat }
        if let at = from.lastIndex(of: "@") {
            if let cat = overrides["@" + String(from[from.index(after: at)...])] { return cat }
        }

        // 2. Gemarkeerd.
        if m.isFlagged { return .important }

        // 3. Correspondent.
        if correspondents.contains(from) { return .important }

        // 4. Lijst of automatisch.
        if m.isMailingList || m.isAutomated { return .other }

        // 5. Automatische afzender-lokalen.
        let local = from.split(separator: "@", maxSplits: 1).first.map(String.init) ?? from
        if autoSenders.contains(where: { local.hasPrefix($0) }) { return .other }

        let my = myAddress.lowercased()
        let myDomain = my.split(separator: "@").last.map(String.init) ?? my
        let fromDomain = from.split(separator: "@").last.map(String.init) ?? from

        // 6. Collega (zelfde domein).
        if fromDomain == myDomain { return .important }

        // 7. Ik sta in `to`.
        if m.to.contains(where: { $0.address.lowercased() == my }) { return .important }

        // 8. In geen enkel to/cc → other, anders important.
        let inToOrCc = m.to.contains(where: { $0.address.lowercased() == my })
            || m.cc.contains(where: { $0.address.lowercased() == my })
        return inToOrCc ? .important : .other
    }
}
