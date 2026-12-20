import Foundation
import MailtijdKit

/// Een bericht dat klaarstaat om te versturen, met een paar seconden om het terug te halen.
struct PendingSend: Identifiable {
    let id = UUID()
    let message: OutgoingMessage
    let context: ComposeContext
    let sendAt: Date
}

/// Ingepland bericht. Bewaard als kant-en-klaar RFC 5322-bericht, zodat het later zonder
/// opstelscherm verstuurd kan worden.
struct ScheduledMail: Codable, Identifiable, Hashable {
    var id = UUID()
    var sendAt: Date
    var subject: String
    var to: [String]
    var recipients: [String]
    var raw: Data
    var inReplyTo: String?

    private static func url(_ cache: DiskCache) -> URL {
        cache.root.appendingPathComponent("uitgaand.json")
    }

    static func load(_ cache: DiskCache) -> [ScheduledMail] {
        guard let d = try? Data(contentsOf: url(cache)) else { return [] }
        return (try? JSONDecoder().decode([ScheduledMail].self, from: d)) ?? []
    }

    static func save(_ list: [ScheduledMail], _ cache: DiskCache) {
        if let d = try? JSONEncoder().encode(list) { try? d.write(to: url(cache), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication]) }
    }
}

extension MailStore {
    static let snoozeFolder = "Gesnoozed"

    // MARK: - Belangrijk (voor Vandaag)

    /// Volgorde: handmatige keuze van de gebruiker, dan het oordeel van de mail-agent
    /// (`$MT_belangrijk`), dan de eigen regels zolang de agent het bericht nog niet zag.
    func category(of m: MessageSummary) -> InboxCategory {
        let overrides = account().categoryOverrides
        if let from = m.from.first?.address.lowercased(), !from.isEmpty {
            if let cat = overrides[from] { return cat }
            if let at = from.lastIndex(of: "@"), let cat = overrides["@" + String(from[from.index(after: at)...])] { return cat }
        }
        if let important = AgentCategory.isImportant(flags: m.flags) {
            return important ? .important : .other
        }
        return InboxClassifier.classify(m, myAddress: account().email, correspondents: correspondents, overrides: overrides)
    }

    /// Inbox-berichten in één categorie (de inbox zelf toont altijd alles; Vandaag gebruikt de
    /// categorie). Berichten die net uit snooze kwamen tellen altijd als Belangrijk.
    func messages(in mailbox: String, category: InboxCategory?) -> [MessageSummary] {
        let all = list(mailbox)
        guard let category, mailbox == inbox?.path else { return all }
        return all.filter { m in
            if let id = m.messageID, returnedFromSnooze.contains(id) { return category == .important }
            return self.category(of: m) == category
        }
    }

    func unreadCount(in mailbox: String, category: InboxCategory) -> Int {
        messages(in: mailbox, category: category).filter { !$0.isSeen }.count
    }

    /// Leert uit Verzonden naar wie ik mail (max. 300 recente berichten).
    func learnCorrespondents() async {
        guard let sent = mailbox(.sent)?.path else { return }
        guard let list = try? await session.run({ try await $0.fetchRecent(mailbox: sent, limit: 300) }) else { return }
        var set = correspondents
        for m in list { for a in m.to + m.cc { set.insert(a.address.lowercased()) } }
        correspondents = set
        UserDefaults.standard.set(Array(set), forKey: key("mailtijd.correspondenten"))
    }

    // MARK: - Gesprekken

    func threads(in mailbox: String, category: InboxCategory?) -> [MessageThread] {
        Threader.threads(messages(in: mailbox, category: category))
    }

    // MARK: - Snoozen

    /// Bericht wegleggen tot `until`. Het verhuist naar de map "Gesnoozed" op de server, zodat het
    /// ook op je andere apparaat uit de inbox is; Mailtijd haalt het op tijd terug.
    func snooze(_ items: [MessageSummary], until: Date) async {
        guard let box = items.first?.mailbox else { return }
        do {
            try await session.run { try await $0.createMailbox(Self.snoozeFolder) }
            for m in items { if let id = m.messageID { snoozed[id] = until } }
            saveSnoozed()
            await apply(.move(ModifiedUTF7.encode(Self.snoozeFolder)), to: items, undoable: false)
            let label = until.formatted(.dateTime.weekday(.wide).hour().minute())
            undo = ("Gesnoozed tot \(label)", { [weak self] in
                guard let self else { return }
                for m in items { if let id = m.messageID { self.snoozed[id] = nil } }
                self.saveSnoozed()
                await self.moveBack(ids: Set(items.compactMap(\.messageID)), to: box)
            })
            if mailboxes.first(where: { ModifiedUTF7.decode($0.path) == Self.snoozeFolder }) == nil {
                await refreshAll()
            }
        } catch {
            lastError = Self.describe(error)
        }
    }

    /// Haalt berichten waarvan de snoozetijd voorbij is terug naar de inbox, ongelezen.
    func wakeSnoozed(now: Date = Date()) async {
        let due = Set(snoozed.filter { $0.value <= now }.map(\.key))
        guard !due.isEmpty, let inbox = inbox?.path else { return }
        await moveBack(ids: due, to: inbox)
        for id in due { snoozed[id] = nil }
        returnedFromSnooze.formUnion(due)
        saveSnoozed()
    }

    private func moveBack(ids: Set<String>, to target: String) async {
        let folder = ModifiedUTF7.encode(Self.snoozeFolder)
        do {
            let list = try await session.run { try await $0.fetchRecent(mailbox: folder, limit: 200) }
            let uids = list.filter { $0.messageID.map(ids.contains) ?? false }.map(\.uid)
            guard !uids.isEmpty else { return }
            try await session.run { try await $0.setFlags(mailbox: folder, uids: uids, add: false, flags: ["\\Seen"]) }
            try await session.run { try await $0.move(mailbox: folder, uids: uids, to: target) }
            try await refresh(target)
        } catch {
            lastError = Self.describe(error)
        }
    }

    private func saveSnoozed() {
        UserDefaults.standard.set(snoozed, forKey: key("mailtijd.snooze"))
    }

    /// Voorstellen zoals Gmail ze geeft.
    static func snoozeOptions(now: Date = Date(), calendar: Calendar = .current) -> [(label: String, date: Date)] {
        func at(_ day: Date, _ hour: Int) -> Date {
            calendar.date(bySettingHour: hour, minute: 0, second: 0, of: day) ?? day
        }
        var out: [(String, Date)] = []
        let hour = calendar.component(.hour, from: now)
        if hour < 17 { out.append(("Later vandaag", at(now, max(hour + 3, 13)))) }
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: now)!
        out.append(("Morgen", at(tomorrow, 8)))
        let weekday = calendar.component(.weekday, from: now) // 1 = zondag
        if weekday != 7 && weekday != 1 {
            let toSat = (7 - weekday + 7) % 7
            out.append(("Dit weekend", at(calendar.date(byAdding: .day, value: toSat, to: now)!, 9)))
        }
        let toMon = (9 - weekday) % 7 == 0 ? 7 : (9 - weekday) % 7
        out.append(("Volgende week", at(calendar.date(byAdding: .day, value: toMon, to: now)!, 8)))
        return out
    }

    // MARK: - Versturen ongedaan maken

    /// Zet een bericht klaar; na `undoSendSeconds` gaat het echt weg, tenzij `cancelPendingSend`.
    func queueSend(_ message: OutgoingMessage, context: ComposeContext) {
        let delay = account().undoSendSeconds
        guard delay > 0 else {
            Task {
                do { try await send(message) } catch { lastError = Self.describe(error) }
            }
            return
        }
        let pending = PendingSend(message: message, context: context, sendAt: Date().addingTimeInterval(TimeInterval(delay)))
        pendingSend = pending
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delay) * 1_000_000_000)
            guard let self, self.pendingSend?.id == pending.id else { return }
            self.pendingSend = nil
            do {
                try await self.send(pending.message)
            } catch {
                self.lastError = "Niet verstuurd: " + Self.describe(error)
            }
        }
    }

    /// Haalt het bericht terug; geeft de opstelcontext terug om verder te schrijven.
    func cancelPendingSend() -> ComposeContext? {
        defer { pendingSend = nil }
        return pendingSend?.context
    }

    // MARK: - Gepland verzenden

    func schedule(_ message: OutgoingMessage, at date: Date) {
        let (bytes, _) = MessageBuilder.build(message)
        outbox.append(ScheduledMail(sendAt: date, subject: message.subject, to: message.to.map(\.address), recipients: message.envelopeRecipients, raw: Data(bytes), inReplyTo: message.inReplyTo))
        outbox.sort { $0.sendAt < $1.sendAt }
        ScheduledMail.save(outbox, cache)
    }

    func unschedule(_ item: ScheduledMail) {
        outbox.removeAll { $0.id == item.id }
        ScheduledMail.save(outbox, cache)
    }

    /// Verstuurt wat aan de beurt is. Draait bij verversen en op de achtergrond; op iOS bepaalt
    /// het systeem wanneer dat mag, dus een ingepland bericht kan iets later vertrekken.
    func flushOutbox(now: Date = Date()) async {
        let due = outbox.filter { $0.sendAt <= now }
        guard !due.isEmpty, let pw = password else { return }
        let acc = account()
        for item in due {
            do {
                try await SMTPClient.send(message: Array(item.raw), from: acc.email, recipients: item.recipients, endpoint: acc.smtpEndpoint, credentials: MailCredentials(username: acc.login, password: pw), connector: NetworkConnector())
                if let sent = mailbox(.sent)?.path {
                    _ = try? await session.run { try await $0.append(mailbox: sent, message: Array(item.raw), flags: ["\\Seen"]) }
                }
                outbox.removeAll { $0.id == item.id }
            } catch {
                lastError = "Ingepland bericht '\(item.subject)' niet verstuurd: " + Self.describe(error)
            }
        }
        ScheduledMail.save(outbox, cache)
    }
}
