import Foundation
import Observation
import MailtijdKit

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
    /// Alles wat nog verstuurd moet worden: in de bedenktijd, ingepland of mislukt.
    /// Kopie van `queue`, voor de schermen.
    var outbox: [QueuedMail] = []
    /// Opstelvensters bij berichten in de bedenktijd, om verder te schrijven na terughalen.
    var sendContexts: [UUID: ComposeContext] = [:]
    @ObservationIgnored private(set) var queue: SendQueue!
    @ObservationIgnored var queueTimer: Task<Void, Never>?
    @ObservationIgnored var isWaking = false
    private var searchHits: [MessageSummary] = []
    @ObservationIgnored private var refreshing: Task<Void, Never>?
    /// Verplaatste berichten per map: een verversing die al liep mag ze niet terugzetten.
    @ObservationIgnored private var movedAway: [String: Set<UInt32>] = [:]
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
    @ObservationIgnored private var inboxCheckedAt = Date.distantPast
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
        let provider = Self.makeProvider(accountID, account)
        session = IMAPSession(connector: NetworkConnector(), settings: provider)
        mailboxes = cache.loadMailboxes()
        for box in mailboxes where box.role == .inbox {
            messages[box.path] = cache.loadList(box.path)
        }
        queue = makeQueue()
        outbox = queue.items
    }

    private static func makeProvider(_ id: String, _ account: @escaping () -> AccountSettings) -> @Sendable () -> (Endpoint, MailCredentials) {
        // Momentopname op de main actor; de sessie leest hem bij elke (her)verbinding.
        let snapshot = SettingsSnapshot()
        snapshot.update(account(), password: Keychain.password(.mail, account: id) ?? "")
        return { snapshot.read() }
    }

    /// Opnieuw verbinden na het wijzigen van de instellingen. Wat nog verstuurd moet worden blijft staan.
    func reset() async {
        idleTask?.cancel()
        await session.disconnect()
        await refreshing?.value // een verversing van de oude instellingen mag niets meer terugschrijven
        movedAway = [:]
        session = IMAPSession(connector: NetworkConnector(), settings: Self.makeProvider(accountID, account))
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

    /// Alles verversen. Loopt er al een, dan wacht je op die.
    func refreshAll() async {
        if let refreshing { return await refreshing.value }
        let task = Task {
            await performRefreshAll()
            refreshing = nil
        }
        refreshing = task
        await task.value
    }

    private func performRefreshAll() async {
        guard account().isComplete else { return }
        isRefreshing = true
        defer { isRefreshing = false }
        do {
            let boxes = try await session.run { try await $0.listMailboxes() }
            mailboxes = boxes
            cache.saveMailboxes(boxes)
            if let inbox { try await refresh(inbox.path) }
            await wakeSnoozed()
            await queue.flush()
            await learnCorrespondents()
            lastError = nil
            lastRefresh = Date()
        } catch {
            lastError = Self.describe(error)
        }
    }

    func refresh(_ mailbox: String) async throws {
        preload(mailbox)
        let result = try await MailboxSync.refresh(mailbox: mailbox, current: list(mailbox), knownValidity: cache.uidValidity(mailbox),
                                                   fullLoadLimit: Self.fullLoadLimit, session: session)
        if result.renumbered {
            cache.removeBodies(mailbox)
            movedAway[mailbox] = nil
        }
        cache.setUIDValidity(result.uidValidity, mailbox: mailbox)
        var fresh = result.messages
        // Previews ophalen voor berichten zonder (server zonder PREVIEW-extensie)
        for m in fresh.prefix(40) where m.preview == nil {
            if let body = try? await self.body(for: m), let i = fresh.firstIndex(where: { $0.id == m.id }) {
                fresh[i].preview = ParsedMessage.parse(body).preview
            }
        }
        if let moved = movedAway[mailbox] { fresh.removeAll { moved.contains($0.uid) } }
        messages[mailbox] = fresh
        serverCount[mailbox] = result.serverCount
        unread[mailbox] = result.serverCount > Self.fullLoadLimit ? result.unread : fresh.filter { !$0.isSeen }.count
        cache.saveList(fresh, mailbox: mailbox)
        // Bij de inbox meteen ook "wacht op antwoord" bijwerken (voor Vandaag).
        if mailbox == inbox?.path {
            inboxCheckedAt = Date()
            await loadWaiting()
        }
    }

    /// Markeert alle ongelezen berichten in een map als gelezen, ook die nog niet geladen
    /// zijn. Ongedaan te maken (alleen die berichten worden weer ongelezen).
    func markAllRead(_ mailbox: String) async {
        do {
            let uids = try await session.run { try await $0.unseenUIDs(mailbox: mailbox) }
            guard !uids.isEmpty else { unread[mailbox] = 0; return }
            try await setSeen(uids, in: mailbox, seen: true)
            let name = mailboxes.first { $0.path == mailbox }.map { $0.title } ?? mailbox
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
            movedAway[box, default: []].formUnion(uids)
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
                if undoable { offerUndo(items.count > 1 ? "\(items.count) gearchiveerd" : "Gearchiveerd", moveBack: items, from: target) }
            case .trash:
                guard let target = mailbox(.trash)?.path, target != box else {
                    try await session.run { try await $0.setFlags(mailbox: box, uids: uids, add: true, flags: ["\\Deleted"]) }
                    return
                }
                try await session.run { try await $0.move(mailbox: box, uids: uids, to: target) }
                if undoable { offerUndo(items.count > 1 ? "\(items.count) naar prullenbak" : "Naar prullenbak", moveBack: items, from: target) }
            case .move(let target):
                try await session.run { try await $0.move(mailbox: box, uids: uids, to: target) }
                if undoable { offerUndo(items.count > 1 ? "\(items.count) verplaatst" : "Verplaatst", moveBack: items, from: target) }
            case .markRead(let r):
                try await session.run { try await $0.setFlags(mailbox: box, uids: uids, add: r, flags: ["\\Seen"]) }
            case .flag(let f):
                try await session.run { try await $0.setFlags(mailbox: box, uids: uids, add: f, flags: ["\\Flagged"]) }
            }
            cache.saveList(messages[box] ?? [], mailbox: box)
        } catch {
            movedAway[box]?.subtract(uids)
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

    /// Een bericht uit de lijst of uit de laatste zoekresultaten (die kunnen ouder zijn dan wat geladen is).
    func message(_ id: MessageSummary.ID, in mailbox: String) -> MessageSummary? {
        list(mailbox).first { $0.id == id } ?? searchHits.first { $0.id == id }
    }

    func search(_ query: String, in mailbox: String) async -> [MessageSummary] {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return [] }
        do {
            let uids = try await session.run { try await $0.search(mailbox: mailbox, text: q) }
            let limited = Array(uids.prefix(100))
            // Een map die nog niet ververst is kan intussen hernummerd zijn.
            let validity = try await session.run { try await $0.select(mailbox) }.uidValidity
            if MailboxSync.isRenumbered(known: cache.uidValidity(mailbox), now: validity) { try await refresh(mailbox) }
            searchHits = try await session.run { try await $0.fetchSummaries(mailbox: mailbox, uids: limited) }
            return searchHits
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
        await afterSending(bytes, inReplyTo: message.inReplyTo)
    }

    /// Kopie in Verzonden (Soverin doet dat niet zelf; Gmail wel, dan zou hij dubbel staan)
    /// en het origineel als beantwoord markeren.
    func afterSending(_ bytes: [UInt8], inReplyTo: String?) async {
        if !account().isGmail, let sent = mailbox(.sent)?.path {
            _ = try? await session.run { try await $0.append(mailbox: sent, message: bytes, flags: ["\\Seen"]) }
        }
        if let inReplyTo, let inbox = inbox?.path,
           let original = list(inbox).first(where: { $0.messageID == inReplyTo }) {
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
            await InboxWatcher.run(connect: {
                let (endpoint, creds) = provider()
                return try await IMAPClient.connect(endpoint: endpoint, credentials: creds, connector: NetworkConnector())
            }, onChange: { await self?.checkInbox() })
        }
    }

    /// Haalt de inbox stil op (zonder foutbalk) en meldt wat nieuw is.
    func checkInbox() async {
        if inbox == nil { await refreshAll() } else { try? await refresh(inbox?.path ?? "INBOX") }
        await notifyNewMail()
    }

    /// Vangnet: is de inbox een tijd niet bijgewerkt, dan zelf kijken.
    func checkInboxIfStale(after seconds: TimeInterval) async {
        if Date().timeIntervalSince(inboxCheckedAt) > seconds { await checkInbox() }
    }

    /// Na slaapstand of een ander netwerk: oude verbindingen weg en opnieuw beginnen.
    func reconnect() async {
        await session.drop()
        startWatching()
        armQueue()
    }

    /// Meldt nieuwe mail in de inbox en werkt het badge-getal bij.
    func notifyNewMail() async {
        await Notifier.newMail(in: list(inbox?.path ?? "INBOX"), account: accountID, enabled: account().notifyNewMail)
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
        case NetError.timeout: return "De server reageert niet."
        case SMTPError.authenticationFailed: return "Inloggen voor verzenden mislukt. Klopt het app-wachtwoord?"
        case SMTPError.recipientRejected(let r, _): return "Adres geweigerd: \(r)"
        case SMTPError.deliveryUncertain: return SendQueue.uncertain
        case SMTPError.unexpectedReply(_, let t): return "De mailserver weigerde het bericht: \(t)"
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
