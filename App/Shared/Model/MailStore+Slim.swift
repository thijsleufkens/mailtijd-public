import Foundation
import MailtijdKit

/// Een bericht in de bedenktijd: nog een paar seconden terug te halen.
struct PendingSend: Identifiable {
    let id: UUID
    let context: ComposeContext
    let sendAt: Date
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
    /// Lukt dat niet (geen netwerk), dan blijft de snooze staan en probeert hij het later weer.
    func wakeSnoozed(now: Date = Date()) async {
        let due = Set(snoozed.filter { $0.value <= now }.map(\.key))
        guard !due.isEmpty, !isWaking, let inbox = inbox?.path else { return }
        isWaking = true
        defer { isWaking = false }
        guard await moveBack(ids: due, to: inbox) else { return }
        for id in due { snoozed[id] = nil }
        returnedFromSnooze.formUnion(due)
        saveSnoozed()
    }

    /// True als het gelukt is (ook als een bericht al elders was teruggezet).
    @discardableResult
    private func moveBack(ids: Set<String>, to target: String) async -> Bool {
        let folder = ModifiedUTF7.encode(Self.snoozeFolder)
        do {
            var uids: [UInt32] = []
            for id in ids {
                uids += try await session.run { try await $0.uids(mailbox: folder, messageID: id) }
            }
            guard !uids.isEmpty else { return true }
            let found = uids
            try await session.run { try await $0.setFlags(mailbox: folder, uids: found, add: false, flags: ["\\Seen"]) }
            try await session.run { try await $0.move(mailbox: folder, uids: found, to: target) }
        } catch {
            lastError = Self.describe(error)
            return false
        }
        do { try await refresh(target) } catch { lastError = Self.describe(error) }
        return true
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

    // MARK: - Verzendwachtrij

    func makeQueue() -> SendQueue {
        let cache = cache
        let q = SendQueue(
            items: cache.loadOutbox(),
            save: { cache.saveOutbox($0) },
            deliver: { [weak self] item in
                guard let self else { throw CancellationError() }
                let acc = self.account()
                guard let pw = self.password else { throw MailtijdError.noPassword }
                try await SMTPClient.send(message: Array(item.raw), from: acc.email, recipients: item.recipients, endpoint: acc.smtpEndpoint,
                                          credentials: MailCredentials(username: acc.login, password: pw), connector: NetworkConnector())
            },
            delivered: { [weak self] item in await self?.afterSending(Array(item.raw), inReplyTo: item.inReplyTo) },
            describe: { MailStore.describe($0) })
        q.onChange = { [weak self] items in self?.queueChanged(items) }
        return q
    }

    private func queueChanged(_ items: [QueuedMail]) {
        // Nieuwe problemen één keer melden; daarna staan ze bij Uitgaand.
        for item in items {
            guard let problem = item.problem, outbox.first(where: { $0.id == item.id })?.problem != problem else { continue }
            lastError = "'\(item.subject)' is nog niet verstuurd en staat in Uitgaand (Instellingen). \(problem)"
        }
        outbox = items
        let ids = Set(items.map(\.id))
        sendContexts = sendContexts.filter { ids.contains($0.key) }
        armQueue()
    }

    /// Zet de wekker op het eerstvolgende bericht. Kijkt minstens elke 30 seconden op de klok,
    /// zodat een Mac die sliep meteen bij is.
    func armQueue() {
        queueTimer?.cancel()
        guard let due = queue.nextDue else { return }
        queueTimer = Task { [weak self] in
            while !Task.isCancelled, due > Date() {
                try? await Task.sleep(for: .seconds(min(30, max(0.05, due.timeIntervalSinceNow))))
            }
            guard !Task.isCancelled else { return }
            // Losse taak: een nieuwe wekker mag een lopende verzending niet afbreken.
            Task { await self?.queue.flush() }
        }
    }

    /// Het nieuwste bericht dat nog terug te halen is (voor de balk onderin).
    var pendingSend: PendingSend? {
        guard let item = outbox.last(where: { $0.isImmediate && $0.attemptedAt == nil && $0.problem == nil && sendContexts[$0.id] != nil }),
              let context = sendContexts[item.id] else { return nil }
        return PendingSend(id: item.id, context: context, sendAt: item.sendAt)
    }

    /// Zet een bericht klaar; na `undoSendSeconds` gaat het echt weg, tenzij `cancelPendingSend`.
    func queueSend(_ message: OutgoingMessage, context: ComposeContext) {
        let delay = account().undoSendSeconds
        let item = queued(message, at: Date().addingTimeInterval(TimeInterval(delay)), immediate: true)
        if delay > 0 { sendContexts[item.id] = context }
        add(item)
    }

    /// Haalt een bericht in de bedenktijd terug; geeft de opstelcontext om verder te schrijven.
    func cancelPendingSend(_ id: UUID) -> ComposeContext? {
        let context = sendContexts[id]
        guard queue.remove(id) != nil else { return nil }
        return context
    }

    /// Gepland verzenden.
    func schedule(_ message: OutgoingMessage, at date: Date) {
        add(queued(message, at: date, immediate: false))
    }

    func unschedule(_ item: QueuedMail) { queue.remove(item.id) }

    /// "Verstuur nu" bij een bericht dat bleef staan.
    func sendNow(_ item: QueuedMail) {
        queue.release(item.id)
        Task { await queue.flush() }
    }

    private func queued(_ message: OutgoingMessage, at date: Date, immediate: Bool) -> QueuedMail {
        let (bytes, _) = MessageBuilder.build(message)
        return QueuedMail(sendAt: date, subject: message.subject, to: message.to.map(\.address), recipients: message.envelopeRecipients,
                          raw: Data(bytes), inReplyTo: message.inReplyTo, immediate: immediate)
    }

    private func add(_ item: QueuedMail) {
        if !queue.add(item) {
            lastError = "'\(item.subject)' kon niet op schijf bewaard worden. Laat Mailtijd open tot het verstuurd is."
        }
    }
}
