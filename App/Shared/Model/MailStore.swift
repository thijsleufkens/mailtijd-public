import Foundation
import Observation
import MailtijdKit

/// Eén IMAP-verbinding die zichzelf herstelt. Alle commando's lopen hierdoor.
actor IMAPSession {
    private var client: IMAPClient?
    private let settings: @Sendable () -> (Endpoint, MailCredentials)

    init(settings: @escaping @Sendable () -> (Endpoint, MailCredentials)) {
        self.settings = settings
    }

    /// Voert `work` uit; bij een netwerk- of protocolfout één keer opnieuw met een verse verbinding.
    func run<T: Sendable>(_ work: @Sendable (IMAPClient) async throws -> T) async throws -> T {
        do {
            return try await work(try await connected())
        } catch let e as IMAPError {
            if case .no = e { throw e } // inhoudelijke weigering: niet opnieuw proberen
            client = nil
            return try await work(try await connected())
        } catch {
            client = nil
            return try await work(try await connected())
        }
    }

    private func connected() async throws -> IMAPClient {
        if let client { return client }
        let (endpoint, creds) = settings()
        let c = try await IMAPClient.connect(endpoint: endpoint, credentials: creds, connector: NetworkConnector())
        client = c
        return c
    }

    func disconnect() async {
        if let client { await client.logout() }
        client = nil
    }
}

enum MailAction: Equatable {
    case archive, trash, markRead(Bool), flag(Bool), move(String)
}

@Observable
final class MailStore {
    var mailboxes: [Mailbox] = []
    var messages: [String: [MessageSummary]] = [:]
    var unread: [String: Int] = [:]
    /// Aantal berichten per map op de server (voor "x van y geladen").
    var serverCount: [String: Int] = [:]
    /// Mappen waarvoor nu oudere berichten worden opgehaald.
    var loadingOlder: Set<String> = []
    /// Mappen tot zoveel berichten laden we altijd helemaal; grotere bij scrollen.
    static let fullLoadLimit = 1000
    var isRefreshing = false
    var lastError: String?
    /// Laatste actie die ongedaan kan worden (toont de "Ongedaan maken"-balk).
    /// Wat de balk onderin aanbiedt; verdwijnt na een paar seconden uit beeld.
    var undo: (label: String, perform: () async -> Void)? {
        didSet { if let undo { lastUndo = (undo.label, undo.perform, Date()) } }
    }
    /// De laatste actie die terug kan, ook als de balk al weg is (voor ⌘Z).
    var lastUndo: (label: String, perform: () async -> Void, at: Date)?
    var lastRefresh: Date?
    /// Adressen waar ik naar mailde (uit Verzonden): signaal voor "Belangrijk".
    var correspondents: Set<String> = []
    /// Message-ID → moment waarop het bericht terugkomt.
    var snoozed: [String: Date] = [:]
    /// Message-ID's die net uit snooze terugkwamen (bovenaan tonen).
    var returnedFromSnooze: Set<String> = []
    /// Bericht dat over een paar seconden verstuurd wordt (ongedaan te maken).
    var pendingSend: PendingSend?
    /// Ingeplande berichten.
    var outbox: [ScheduledMail] = []
    /// Openstaande facturen ($MT_admin zonder $MT_geboekt) uit inbox en archief.
    var adminItems: [AdminItem] = []
    /// Of de administratie nu van de server wordt opgehaald.
    var adminLoading = false
    /// Verzonden mail waarop nog geen antwoord kwam (agent-label $MT_wacht).
    var waitingItems: [MessageSummary] = []
    /// Berichten die nu naar de boekhouding gaan (message-id's, voor de spinner).
    var bookkeepingBusy: Set<String> = []

    /// Vast id van het account; de instellingen zelf kunnen veranderen.
    let accountID: String
    let cache: DiskCache
    var session: IMAPSession
    private var idleTask: Task<Void, Never>?
    let account: () -> AccountSettings

    /// UserDefaults-sleutel voor dit account (het eerste account houdt de oude naam).
    func key(_ base: String) -> String {
        accountID == AccountSettings.firstID ? base : "\(base).\(accountID)"
    }

    var password: String? { Keychain.password(.mail, account: accountID) }

    init(accountID: String, account: @escaping () -> AccountSettings) {
        self.accountID = accountID
        self.account = account
        cache = DiskCache(account: accountID)
        correspondents = Set(UserDefaults.standard.stringArray(forKey: accountID == AccountSettings.firstID ? "mailtijd.correspondenten" : "mailtijd.correspondenten.\(accountID)") ?? [])
        snoozed = (UserDefaults.standard.dictionary(forKey: accountID == AccountSettings.firstID ? "mailtijd.snooze" : "mailtijd.snooze.\(accountID)") as? [String: Date]) ?? [:]
        outbox = ScheduledMail.load(cache)
        let provider = Self.makeProvider(accountID, account)
        session = IMAPSession(settings: provider)
        mailboxes = cache.loadMailboxes()
        for box in mailboxes where box.role == .inbox {
            messages[box.path] = cache.loadList(box.path)
        }
    }

    private static func makeProvider(_ id: String, _ account: @escaping () -> AccountSettings) -> @Sendable () -> (Endpoint, MailCredentials) {
        // Momentopname op de main actor; de sessie leest hem bij elke (her)verbinding.
        let snapshot = SettingsSnapshot()
        snapshot.update(account(), password: Keychain.password(.mail, account: id) ?? "")
        return { snapshot.read() }
    }

    /// Opnieuw verbinden na het wijzigen van de instellingen.
    func reset() async {
        idleTask?.cancel()
        await session.disconnect()
        session = IMAPSession(settings: Self.makeProvider(accountID, account))
        messages = [:]
        mailboxes = []
        adminItems = []
        cache.removeAll()
    }

    var inbox: Mailbox? { mailboxes.first { $0.role == .inbox } }
    func mailbox(_ role: MailboxRole) -> Mailbox? {
        if let m = mailboxes.first(where: { $0.role == role }) { return m }
        // Gmail heeft geen archiefmap: archiveren = naar Alle berichten (label Inbox eraf).
        if role == .archive { return mailboxes.first { $0.role == .all } }
        return nil
    }

    /// Wat er nu in het geheugen staat; puur, dus veilig vanuit een view.
    func list(_ mailbox: String) -> [MessageSummary] {
        messages[mailbox] ?? []
    }

    /// Zet de lokale kopie klaar zodat een map direct iets toont.
    func preload(_ mailbox: String) {
        guard messages[mailbox] == nil else { return }
        let cached = cache.loadList(mailbox)
        if !cached.isEmpty { messages[mailbox] = cached }
    }

    // MARK: - Verversen

    func refreshAll() async {
        guard account().isComplete else { return }
        isRefreshing = true
        defer { isRefreshing = false }
        do {
            let boxes = try await session.run { try await $0.listMailboxes() }
            mailboxes = boxes
            cache.saveMailboxes(boxes)
            if let inbox { try await refresh(inbox.path) }
            await wakeSnoozed()
            await flushOutbox()
            await learnCorrespondents()
            lastError = nil
            lastRefresh = Date()
        } catch {
            lastError = Self.describe(error)
        }
    }

    func refresh(_ mailbox: String) async throws {
        preload(mailbox)
        let current = list(mailbox)
        let fresh: [MessageSummary]
        if let maxUID = current.map(\.uid).max(), current.count >= 20 {
            let newer = try await session.run { try await $0.fetchNewer(mailbox: mailbox, than: maxUID) }
            // Vlaggen en verwijderingen van wat we al hebben bijwerken
            let minUID = current.map(\.uid).min() ?? 1
            let flags = try await session.run { try await $0.fetchFlags(mailbox: mailbox, uids: minUID...maxUID) }
            var kept = current.compactMap { m -> MessageSummary? in
                guard let f = flags[m.uid] else { return nil }
                var copy = m
                copy.flags = f
                return copy
            }
            kept.append(contentsOf: newer)
            fresh = kept.sorted { $0.date > $1.date }
        } else {
            fresh = try await session.run { try await $0.fetchRecent(mailbox: mailbox, limit: 150) }
        }
        var complete = fresh
        // Wat staat er echt op de server? Kleine mappen vullen we aan tot alles er is;
        // van grote mappen onthouden we alleen hoeveel er zijn.
        let all = try await session.run { try await $0.allUIDs(mailbox: mailbox) }
        serverCount[mailbox] = all.count
        let onServer = Set(all)
        complete.removeAll { !onServer.contains($0.uid) }
        if all.count <= Self.fullLoadLimit {
            let have = Set(complete.map(\.uid))
            let missing = all.filter { !have.contains($0) }
            for start in stride(from: 0, to: missing.count, by: 300) {
                let chunk = Array(missing[start..<min(start + 300, missing.count)])
                complete += try await session.run { try await $0.fetchSummaries(mailbox: mailbox, uids: chunk) }
            }
            complete.sort { $0.date > $1.date }
        }
        var withPreviews = complete
        // Previews ophalen voor berichten zonder (server zonder PREVIEW-extensie)
        let missing = withPreviews.prefix(40).filter { $0.preview == nil }
        for m in missing {
            if let body = try? await self.body(for: m), let i = withPreviews.firstIndex(where: { $0.id == m.id }) {
                withPreviews[i].preview = ParsedMessage.parse(body).preview
            }
        }
        messages[mailbox] = withPreviews
        if all.count > Self.fullLoadLimit {
            // Niet alles is geladen: het aantal ongelezen komt van de server.
            unread[mailbox] = (try? await session.run { try await $0.unseenUIDs(mailbox: mailbox) })?.count
                ?? withPreviews.filter { !$0.isSeen }.count
        } else {
            unread[mailbox] = withPreviews.filter { !$0.isSeen }.count
        }
        cache.saveList(withPreviews, mailbox: mailbox)
        // Bij de inbox meteen ook "wacht op antwoord" bijwerken (voor Vandaag).
        if mailbox == inbox?.path { await loadWaiting() }
    }

    /// Markeert alle ongelezen berichten in een map als gelezen, ook die nog niet geladen
    /// zijn. Ongedaan te maken (alleen die berichten worden weer ongelezen).
    func markAllRead(_ mailbox: String) async {
        do {
            let uids = try await session.run { try await $0.unseenUIDs(mailbox: mailbox) }
            guard !uids.isEmpty else { unread[mailbox] = 0; return }
            try await setSeen(uids, in: mailbox, seen: true)
            let name = mailboxes.first { $0.path == mailbox }.map { MailboxLabel(box: $0, unread: 0).title } ?? mailbox
            undo = ("\(uids.count) gelezen in \(name)", { [weak self] in
                try? await self?.setSeen(uids, in: mailbox, seen: false)
            })
        } catch {
            lastError = Self.describe(error)
        }
    }

    private func setSeen(_ uids: [UInt32], in mailbox: String, seen: Bool) async throws {
        for start in stride(from: 0, to: uids.count, by: 500) {
            let chunk = Array(uids[start..<min(start + 500, uids.count)])
            try await session.run { try await $0.setFlags(mailbox: mailbox, uids: chunk, add: seen, flags: ["\\Seen"]) }
        }
        let set = Set(uids)
        if var list = messages[mailbox] {
            for i in list.indices where set.contains(list[i].uid) {
                if seen { list[i].flags.insert("\\Seen") } else { list[i].flags.remove("\\Seen") }
            }
            messages[mailbox] = list
            cache.saveList(list, mailbox: mailbox)
        }
        unread[mailbox] = seen ? 0 : uids.count
    }

    /// Zijn er nog berichten op de server die niet geladen zijn?
    func hasOlder(_ mailbox: String) -> Bool {
        guard let total = serverCount[mailbox] else { return true }
        return list(mailbox).count < total
    }

    /// Haalt de volgende 200 oudere berichten op (op volgorde van de server, dus ook in
    /// mappen met veel gaten in de UID's).
    func loadOlder(_ mailbox: String) async {
        guard !loadingOlder.contains(mailbox) else { return }
        loadingOlder.insert(mailbox)
        defer { loadingOlder.remove(mailbox) }
        let current = list(mailbox)
        do {
            let all = try await session.run { try await $0.allUIDs(mailbox: mailbox) }
            serverCount[mailbox] = all.count
            let have = Set(current.map(\.uid))
            let minUID = current.map(\.uid).min() ?? UInt32.max
            let next = Array(all.filter { $0 < minUID && !have.contains($0) }.suffix(200))
            guard !next.isEmpty else { return }
            let older = try await session.run { try await $0.fetchSummaries(mailbox: mailbox, uids: next) }
            messages[mailbox] = (list(mailbox) + older).sorted { $0.date > $1.date }
            cache.saveList(messages[mailbox] ?? [], mailbox: mailbox)
        } catch {
            lastError = Self.describe(error)
        }
    }

    // MARK: - Lezen

    func body(for m: MessageSummary) async throws -> [UInt8] {
        if let cached = cache.body(for: m) { return cached }
        let bytes = try await session.run { try await $0.fetchRaw(mailbox: m.mailbox, uid: m.uid) }
        cache.saveBody(bytes, for: m)
        return bytes
    }

    func open(_ m: MessageSummary) async -> ParsedMessage? {
        guard let bytes = try? await body(for: m) else { return nil }
        if !m.isSeen { await apply(.markRead(true), to: [m], undoable: false) }
        return ParsedMessage.parse(bytes)
    }

    // MARK: - Acties

    func apply(_ action: MailAction, to items: [MessageSummary], undoable: Bool = true) async {
        guard let box = items.first?.mailbox else { return }
        let uids = items.map(\.uid)
        let before = messages[box] ?? []
        // Eerst het scherm, dan de server: voelt direct
        switch action {
        case .archive, .trash, .move:
            messages[box] = before.filter { !uids.contains($0.uid) }
        case .markRead(let r):
            update(box, uids) { if r { $0.flags.insert("\\Seen") } else { $0.flags.remove("\\Seen") } }
        case .flag(let f):
            update(box, uids) { if f { $0.flags.insert("\\Flagged") } else { $0.flags.remove("\\Flagged") } }
        }
        unread[box] = (messages[box] ?? []).filter { !$0.isSeen }.count
        do {
            switch action {
            case .archive:
                guard let target = mailbox(.archive)?.path else { throw MailtijdError.noArchive }
                try await session.run { try await $0.move(mailbox: box, uids: uids, to: target) }
                if undoable { offerUndo("Gearchiveerd", moveBack: items, from: target) }
            case .trash:
                guard let target = mailbox(.trash)?.path, target != box else {
                    try await session.run { try await $0.setFlags(mailbox: box, uids: uids, add: true, flags: ["\\Deleted"]) }
                    return
                }
                try await session.run { try await $0.move(mailbox: box, uids: uids, to: target) }
                if undoable { offerUndo("Naar prullenbak", moveBack: items, from: target) }
            case .move(let target):
                try await session.run { try await $0.move(mailbox: box, uids: uids, to: target) }
                if undoable { offerUndo("Verplaatst", moveBack: items, from: target) }
            case .markRead(let r):
                try await session.run { try await $0.setFlags(mailbox: box, uids: uids, add: r, flags: ["\\Seen"]) }
            case .flag(let f):
                try await session.run { try await $0.setFlags(mailbox: box, uids: uids, add: f, flags: ["\\Flagged"]) }
            }
            cache.saveList(messages[box] ?? [], mailbox: box)
        } catch {
            messages[box] = before
            unread[box] = before.filter { !$0.isSeen }.count
            lastError = Self.describe(error)
        }
    }

    func update(_ mailbox: String, _ uids: [UInt32], _ change: (inout MessageSummary) -> Void) {
        guard var list = messages[mailbox] else { return }
        for i in list.indices where uids.contains(list[i].uid) { change(&list[i]) }
        messages[mailbox] = list
    }

    /// Na verplaatsen staan de berichten in de doelmap onder nieuwe UID's; we zoeken ze terug op Message-ID.
    private func offerUndo(_ label: String, moveBack items: [MessageSummary], from target: String) {
        let original = items.first?.mailbox ?? "INBOX"
        let ids = Set(items.compactMap(\.messageID))
        undo = (label, { [weak self] in
            guard let self else { return }
            do {
                // Op Message-ID zoeken: in Gmail's Alle berichten staat een oud bericht niet achteraan.
                var back: [UInt32] = []
                for id in ids {
                    back += try await self.session.run { try await $0.uids(mailbox: target, messageID: id) }
                }
                if self.mailboxes.first(where: { $0.path == target })?.role == .all {
                    // Uit Alle berichten verplaatsen kan in Gmail niet; kopiëren zet het label Inbox terug.
                    try await self.session.run { try await $0.copy(mailbox: target, uids: back, to: original) }
                } else {
                    try await self.session.run { try await $0.move(mailbox: target, uids: back, to: original) }
                }
                try await self.refresh(original)
            } catch {
                self.lastError = Self.describe(error)
            }
        })
    }

    // MARK: - Zoeken

    func search(_ query: String, in mailbox: String) async -> [MessageSummary] {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return [] }
        do {
            let uids = try await session.run { try await $0.search(mailbox: mailbox, text: q) }
            let limited = Array(uids.prefix(100))
            return try await session.run { try await $0.fetchSummaries(mailbox: mailbox, uids: limited) }
        } catch {
            lastError = Self.describe(error)
            return []
        }
    }

    /// Draait de laatste actie terug (knop in de balk of ⌘Z), één keer.
    func performUndo() {
        guard let action = lastUndo?.perform else { return }
        undo = nil
        lastUndo = nil
        Task { await action() }
    }

    // MARK: - Versturen

    func send(_ message: OutgoingMessage) async throws {
        let acc = account()
        guard let pw = password else { throw MailtijdError.noPassword }
        let (bytes, _) = MessageBuilder.build(message)
        try await SMTPClient.send(message: bytes, from: acc.email, recipients: message.envelopeRecipients, endpoint: acc.smtpEndpoint, credentials: MailCredentials(username: acc.login, password: pw), connector: NetworkConnector())
        // Kopie in Verzonden (Soverin doet dat niet zelf; Gmail wel, dan zou hij dubbel staan)
        if !acc.isGmail, let sent = mailbox(.sent)?.path {
            _ = try? await session.run { try await $0.append(mailbox: sent, message: bytes, flags: ["\\Seen"]) }
        }
        if let replied = message.inReplyTo, let inbox = inbox?.path,
           let original = list(inbox).first(where: { $0.messageID == replied }) {
            _ = try? await session.run { try await $0.setFlags(mailbox: inbox, uids: [original.uid], add: true, flags: ["\\Answered"]) }
            update(inbox, [original.uid]) { $0.flags.insert("\\Answered") }
        }
    }

    func saveDraft(_ message: OutgoingMessage) async throws {
        guard let drafts = mailbox(.drafts)?.path else { throw MailtijdError.noDrafts }
        let (bytes, _) = MessageBuilder.build(message)
        try await session.run { try await $0.append(mailbox: drafts, message: bytes, flags: ["\\Seen", "\\Draft"]) }
    }

    // MARK: - Live meekijken (IDLE)

    /// Houdt een tweede verbinding open op de inbox en ververst zodra er iets binnenkomt.
    func startWatching() {
        idleTask?.cancel()
        guard account().isComplete else { return }
        let provider = Self.makeProvider(accountID, account)
        idleTask = Task { [weak self] in
            var backoff: UInt64 = 2
            while !Task.isCancelled {
                do {
                    let (endpoint, creds) = provider()
                    let watcher = try await IMAPClient.connect(endpoint: endpoint, credentials: creds, connector: NetworkConnector())
                    backoff = 2
                    while !Task.isCancelled {
                        let changed = try await watcher.waitForChanges(mailbox: "INBOX")
                        if changed, let self {
                            try? await self.refresh(self.inbox?.path ?? "INBOX")
                            await Notifier.newMail(in: self.list(self.inbox?.path ?? "INBOX"), enabled: self.account().notifyNewMail)
                        }
                    }
                    await watcher.logout()
                } catch {
                    try? await Task.sleep(nanoseconds: backoff * 1_000_000_000)
                    backoff = min(backoff * 2, 300)
                }
            }
        }
    }

    func stopWatching() {
        idleTask?.cancel()
        idleTask = nil
    }

    // MARK: - Contacten

    /// Adressen uit recente mail, voor aanvullen in het opstelscherm.
    var knownAddresses: [EmailAddress] {
        var seen = Set<String>()
        var out: [EmailAddress] = []
        for list in messages.values {
            for m in list {
                for a in m.from + m.to + m.cc where seen.insert(a.address.lowercased()).inserted {
                    out.append(a)
                }
            }
        }
        return out
    }

    static func describe(_ error: Error) -> String {
        switch error {
        case IMAPError.no(let t): return "De server weigerde: \(t)"
        case IMAPError.bad(let t): return "Onverwacht antwoord van de server: \(t)"
        case IMAPError.bye: return "De server verbrak de verbinding."
        case NetError.connectFailed(let t): return "Geen verbinding: \(t)"
        case NetError.connectionClosed: return "Verbinding verbroken."
        case SMTPError.authenticationFailed: return "Inloggen voor verzenden mislukt. Klopt het app-wachtwoord?"
        case SMTPError.recipientRejected(let r, _): return "Adres geweigerd: \(r)"
        case let e as MailtijdError: return e.description
        default: return error.localizedDescription
        }
    }
}

nonisolated enum MailtijdError: Error, CustomStringConvertible {
    case noPassword, noArchive, noDrafts, noCalendar

    var description: String {
        switch self {
        case .noPassword: return "Er is nog geen app-wachtwoord ingesteld."
        case .noArchive: return "Er is geen archiefmap. Maak er een aan in Soverin of kies Verplaatsen."
        case .noDrafts: return "Er is geen map voor concepten."
        case .noCalendar: return "Er is geen agenda ingesteld."
        }
    }
}

/// Thread-veilige kopie van de inloggegevens voor de netwerk-actor.
nonisolated final class SettingsSnapshot: @unchecked Sendable {
    private let lock = NSLock()
    private var endpoint = Endpoint(host: "", port: 993)
    private var creds = MailCredentials(username: "", password: "")

    func update(_ s: AccountSettings, password pw: String) {
        lock.withLock {
            endpoint = s.imapEndpoint
            creds = MailCredentials(username: s.login, password: pw)
        }
    }

    func read() -> (Endpoint, MailCredentials) {
        lock.withLock { (endpoint, creds) }
    }
}
