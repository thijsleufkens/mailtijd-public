import Foundation
import Network
import Observation
#if os(macOS)
import AppKit
#else
import UIKit
#endif
import MailtijdKit

/// Wat er in het hoofdvenster geselecteerd is.
/// Weergave van de agenda.
enum AgendaMode: String, CaseIterable, Identifiable {
    case day = "Dag", workweek = "Werkweek", week = "Week", list = "Lijst"
    var id: String { rawValue }
    /// Hoeveel dagen het maandoverzicht markeert.
    var highlightDays: Int {
        switch self {
        case .day, .list: return 1
        case .workweek: return 5
        case .week: return 7
        }
    }
}

enum SidebarItem: Hashable {
    case today
    /// Map `path` van account `account` (id).
    case mailbox(String, account: String)
    case agenda
    /// Openstaande facturen ($MT_admin zonder $MT_geboekt) van alle accounts van het profiel.
    case admin
    /// Ingeplande en niet-verstuurde mail van alle accounts van het profiel.
    case outbox
}

/// Een bericht in Uitgaand, met het account waar het vandaan gaat.
struct WaitingMail: Identifiable {
    let account: String
    let mail: QueuedMail
    var id: UUID { mail.id }
}

@Observable
final class AppModel {
    /// Eén model voor de hele app, ook voor de achtergrondtaak op iOS: twee verzendwachtrijen
    /// op hetzelfde bestand zouden mail dubbel kunnen versturen.
    static let shared = AppModel()

    /// Alle accounts, van beide profielen.
    var accounts: [AccountSettings] {
        didSet {
            AccountSettings.saveAll(accounts)
            makeStores()
        }
    }
    /// Eén MailStore per account (op id).
    private(set) var stores: [String: MailStore] = [:]
    /// Het profiel dat nu in beeld is. Mailtijd mengt nooit: je ziet alleen de accounts van dit profiel.
    var profile: Profile {
        didSet {
            UserDefaults.standard.set(profile.rawValue, forKey: "mailtijd.profiel")
            guard profile != oldValue else { return }
            activeAccountID = accounts(in: profile).first?.id ?? activeAccountID
            selection = .today
            Task { await profileChanged() }
        }
    }
    /// Het account waarvan nu een map open is (of het eerste van het profiel).
    var activeAccountID: String
    let calendar: CalendarStore

    /// Instellingen van het actieve account. Schrijven gaat naar de lijst (en wordt bewaard).
    var account: AccountSettings {
        get { accounts.first { $0.id == activeAccountID } ?? accounts[0] }
        set {
            if let i = accounts.firstIndex(where: { $0.id == newValue.id }) { accounts[i] = newValue }
        }
    }
    /// De mail van het actieve account.
    var mail: MailStore { store(activeAccountID) }
    /// Het account dat nu een bericht aan het versturen is (voor de "Ongedaan maken"-balk).
    var sendingStore: MailStore? { stores.values.first { $0.pendingSend != nil } }
    /// Een store met een foutmelding of een actie om ongedaan te maken (actieve eerst).
    var errorStore: MailStore? { mail.lastError != nil ? mail : stores.values.first { $0.lastError != nil } }

    /// Alles wat nog verstuurd moet worden in dit profiel, eerst wat het eerst weggaat.
    var waitingMail: [WaitingMail] {
        profileAccounts.flatMap { a in store(a.id).outbox.filter(\.isWaiting).map { WaitingMail(account: a.id, mail: $0) } }
            .sorted { $0.mail.sendAt < $1.mail.sendAt }
    }

    /// Naar de inbox van het actieve account.
    var inboxSelection: SidebarItem { .mailbox(mail.inbox?.path ?? "INBOX", account: activeAccountID) }

    /// Voor elk account een store, vóórdat een scherm erom vraagt. Tijdens het tekenen `stores`
    /// wijzigen laat SwiftUI eindeloos opnieuw tekenen.
    private func makeStores() {
        for a in accounts where stores[a.id] == nil { stores[a.id] = strays.removeValue(forKey: a.id) ?? newStore(a.id) }
    }

    /// Stores van accounts die (nog) niet in de lijst staan; bewust niet geobserveerd.
    @ObservationIgnored private var strays: [String: MailStore] = [:]

    func store(_ id: String) -> MailStore {
        if let s = stores[id] ?? strays[id] { return s }
        let s = newStore(id)
        strays[id] = s
        return s
    }

    private func newStore(_ id: String) -> MailStore {
        let fallback = accounts.first { $0.id == id } ?? AccountSettings()
        return MailStore(accountID: id, account: { [weak self] in self?.accounts.first { $0.id == id } ?? fallback })
    }

    func accounts(in p: Profile) -> [AccountSettings] { accounts.filter { $0.profile == p } }
    var profileAccounts: [AccountSettings] { accounts(in: profile) }

    /// Het account met de agenda van dit profiel (het eerste met CalDAV). Uitnodigingen en
    /// antwoorden gaan altijd vanaf dit account, ongeacht welke map open is.
    var calendarAccount: AccountSettings {
        profileAccounts.first(where: \.hasCalendar) ?? {
            var none = profileAccounts.first ?? accounts[0]
            none.caldavUsername = ""
            return none
        }()
    }
    var calendarMail: MailStore { store(calendarAccount.id) }

    /// Account toevoegen in het huidige profiel; geeft het nieuwe id.
    @discardableResult
    func addAccount(_ new: AccountSettings) -> String {
        var a = new
        if a.id == AccountSettings.firstID || accounts.contains(where: { $0.id == a.id }) { a.id = UUID().uuidString.lowercased() }
        accounts.append(a)
        return a.id
    }

    func removeAccount(_ id: String) async {
        guard id != AccountSettings.firstID else { return }
        if let s = stores[id] {
            s.stopWatching()
            await s.reset()
            s.queue.removeAll()
        }
        await Notifier.forget(account: id)
        stores[id] = nil
        Keychain.setPassword("", for: .mail, account: id)
        Keychain.setPassword("", for: .calendar, account: id)
        accounts.removeAll { $0.id == id }
        if activeAccountID == id { activeAccountID = profileAccounts.first?.id ?? accounts[0].id }
    }
    let contacts = AppleContacts()
    var selection: SidebarItem? = .today {
        didSet {
            if case .mailbox(_, let id) = selection, id != activeAccountID { activeAccountID = id }
        }
    }
    var composing: ComposeContext?
    /// Open opstelvensters (Mac): venster-id → begininhoud.
    var composeWindows: [UUID: ComposeContext] = [:]
    /// Open afspraakvensters (Mac): afspraak-id → afspraak.
    var eventWindows: [String: EventOccurrence] = [:]
    var showSettings = false
    /// Cmd-K-commandopalet openen.
    var showPalette = false
    /// Verzoek om een bericht te openen; de view zet hem daarna weer op nil.
    var openMessage: MessageSummary.ID?
    /// Afspraak in het rechterdeel (iPad en Mac); op de iPhone opent hij als sheet.
    var selectedEvent: EventOccurrence?
    /// Gekozen dag en weergave in de agenda (gedeeld door maandoverzicht en agenda).
    var agendaDay = Date()
    var agendaMode: AgendaMode = .workweek

    init() {
        let list = AccountSettings.loadAll()
        accounts = list
        let p = Profile(rawValue: UserDefaults.standard.string(forKey: "mailtijd.profiel") ?? "") ?? .zakelijk
        profile = p
        activeAccountID = list.first { $0.profile == p }?.id ?? list[0].id
        // De stores lezen de instellingen via een closure, zodat wijzigingen direct gelden.
        var model: AppModel?
        calendar = CalendarStore(account: { model?.calendarAccount ?? list[0] })
        model = self
        calendar.mailScheduling = { [weak self] method, ics, to, summary in
            guard let self else { return }
            var m = OutgoingMessage(from: self.calendarAccount.fromAddress, to: to,
                                    subject: (method == "CANCEL" ? "Afgezegd: " : "Uitnodiging: ") + summary,
                                    body: method == "CANCEL" ? "Deze afspraak gaat niet door." : "Je bent uitgenodigd voor: \(summary)")
            m.calendar = (method: method, ics: ics)
            try await self.calendarMail.send(m)
        }
        makeStores()
        calendar.restore()
    }

    enum ReplyMode: Hashable { case send, note(String), silent }

    /// Antwoorden op een uitnodiging, zoals in Outlook: direct verzenden, met een bericht,
    /// of alleen in je eigen agenda zetten. Een bericht gaat als eigen iMIP-REPLY (met de
    /// tekst erin); de server stuurt dan zelf niets, anders krijgt de organisator er twee.
    func respond(to o: EventOccurrence, status: Attendee.Status, mode: ReplyMode) async throws {
        let serverWould = calendar.serverSendsReplies(for: o.event.uid)
        switch mode {
        case .silent:
            try await calendar.respond(o, status: status, serverMails: false)
        case .send where serverWould:
            try await calendar.respond(o, status: status, serverMails: true)
        case .send:
            try await calendar.respond(o, status: status, serverMails: false)
            try await mailReply(o, status: status, note: "")
        case .note(let text):
            try await calendar.respond(o, status: status, serverMails: false)
            try await mailReply(o, status: status, note: text)
        }
    }

    private func mailReply(_ o: EventOccurrence, status: Attendee.Status, note: String) async throws {
        guard let organizer = o.event.organizer, let ics = calendar.storedICS(for: o.event.uid) else { throw MailtijdError.noCalendar }
        let me = calendar.myAttendeeAddress(in: o.event)
        guard let reply = ICalWriter.reply(to: ics, attendee: me, name: calendarAccount.displayName, status: status,
                                           comment: note.isEmpty ? nil : note) else { throw MailtijdError.noCalendar }
        let (prefix, verb): (String, String) = switch status {
        case .accepted: ("Geaccepteerd", "accepteert")
        case .tentative: ("Voorlopig", "accepteert voorlopig")
        case .declined: ("Geweigerd", "weigert")
        default: ("Antwoord", "antwoordt op")
        }
        let name = calendarAccount.displayName.isEmpty ? me : calendarAccount.displayName
        var body = "\(name) \(verb) \"\(o.event.summary)\".\n"
        if !note.isEmpty { body += "\n\(note)\n" }
        body += signature(for: calendarAccount.id)
        var m = OutgoingMessage(from: calendarAccount.fromAddress, to: [organizer], subject: "\(prefix): \(o.event.summary)", body: body)
        m.calendar = (method: "REPLY", ics: reply)
        try await calendarMail.send(m)
    }

    /// Beantwoorden / allen beantwoorden / doorsturen vanuit een afspraak (gewone mail).
    func composeAbout(_ o: EventOccurrence, kind: EventMailKind) {
        let e = o.event
        let mine: (EmailAddress) -> Bool = { self.calendarAccount.isMine($0.address) }
        var to: [EmailAddress] = []
        switch kind {
        case .reply:
            if let org = e.organizer, !mine(org) { to = [org] }
        case .replyAll:
            var seen = Set<String>()
            for a in [e.organizer].compactMap({ $0 }) + e.attendees.map(\.address) where !mine(a) && seen.insert(a.address.lowercased()).inserted {
                to.append(a)
            }
        case .forward:
            break
        }
        let f = Date.FormatStyle(date: .complete, time: .shortened).locale(Locale(identifier: "nl_NL"))
        let t = Date.FormatStyle(date: .omitted, time: .shortened).locale(Locale(identifier: "nl_NL"))
        var details = "\(e.summary)\n"
        details += e.isAllDay ? o.start.formatted(.dateTime.weekday(.wide).day().month(.wide).year().locale(Locale(identifier: "nl_NL"))) : "\(o.start.formatted(f)) – \(o.end.formatted(t))"
        if let l = e.location, !l.isEmpty { details += "\n\(l)" }
        if let u = e.conferenceURL { details += "\nDeelnemen: \(u.absoluteString)" }
        var ctx = ComposeContext(to: to, subject: (kind == .forward ? "FW: " : "RE: ") + e.summary)
        ctx.accountID = calendarAccount.id
        ctx.body = "\n" + signature(for: calendarAccount.id) + "\n\n-----\n" + details + (kind == .forward && (e.notes ?? "").isEmpty == false ? "\n\n" + (e.notes ?? "") : "")
        if kind == .forward, let ics = calendar.storedICS(for: e.uid) {
            ctx.attachments = [ComposeAttachment(filename: "afspraak.ics", mimeType: "text/calendar", data: Array(ics.utf8))]
        }
        composing = ctx
    }

    /// Stel de organisator een ander tijdstip voor (iMIP COUNTER plus leesbare mail).
    func proposeTime(for o: EventOccurrence, start: Date, end: Date, note: String) async throws {
        guard let organizer = o.event.organizer,
              let ics = calendar.storedICS(for: o.event.uid) else { throw MailtijdError.noCalendar }
        let me = calendar.myAttendeeAddress(in: o.event)
        guard let counter = ICalWriter.counter(to: ics, attendee: me, name: calendarAccount.displayName,
                                               start: start, end: end, comment: note.isEmpty ? nil : note) else { throw MailtijdError.noCalendar }
        let f = Date.FormatStyle(date: .complete, time: .shortened).locale(Locale(identifier: "nl_NL"))
        let t = Date.FormatStyle(date: .omitted, time: .shortened).locale(Locale(identifier: "nl_NL"))
        var body = "Ik stel een ander tijdstip voor \"\(o.event.summary)\":\n\n"
        body += "Nu: \(o.start.formatted(f)) – \(o.end.formatted(t))\n"
        body += "Voorstel: \(start.formatted(f)) – \(end.formatted(t))\n"
        if !note.isEmpty { body += "\n\(note)\n" }
        body += signature(for: calendarAccount.id)
        var m = OutgoingMessage(from: calendarAccount.fromAddress, to: [organizer],
                                subject: "Nieuw tijdstip voorgesteld: " + o.event.summary, body: body)
        m.calendar = (method: "COUNTER", ics: counter)
        try await calendarMail.send(m)
    }

    /// Alleen het allereerste account moet ingesteld zijn; extra accounts komen via Instellingen.
    var needsOnboarding: Bool {
        let first = accounts[0]
        return !first.isComplete || Keychain.password(.mail, account: first.id) == nil
    }

    /// Accounts die klaar zijn om te verbinden.
    var readyAccounts: [AccountSettings] {
        accounts.filter { $0.isComplete && Keychain.password(.mail, account: $0.id) != nil }
    }

    /// Alle accounts verversen en bewaken (ook die van het andere profiel, voor meldingen);
    /// de agenda alleen van het huidige profiel.
    func start() async {
        guard !needsOnboarding else { return }
        await Notifier.requestPermission()
        await withTaskGroup(of: Void.self) { group in
            for a in readyAccounts {
                let s = store(a.id)
                group.addTask { @MainActor in await s.refreshAll() }
            }
            group.addTask { @MainActor in await self.calendar.load(force: true) }
        }
        for a in readyAccounts {
            store(a.id).startWatching()
            store(a.id).armQueue()
        }
        startTicking()
        watchNetwork()
    }

    @ObservationIgnored private var pathMonitor: NWPathMonitor?
    @ObservationIgnored private var lastInterface: String?
    @ObservationIgnored private var reconnectTask: Task<Void, Never>?

    /// Slaapstand of een ander netwerk maakt open verbindingen stuk, vaak zonder dat dat te
    /// merken is. Dan meteen opnieuw verbinden.
    private func watchNetwork() {
        guard pathMonitor == nil else { return }
        let monitor = NWPathMonitor()
        pathMonitor = monitor
        var isFirst = true
        monitor.pathUpdateHandler = { [weak self] path in
            // Nil = geen netwerk.
            let interface = path.status == .satisfied ? path.availableInterfaces.first?.name ?? "?" : nil
            MainActor.assumeIsolated {
                guard let self else { return }
                defer { self.lastInterface = interface; isFirst = false }
                if !isFirst, interface != nil, interface != self.lastInterface { self.scheduleReconnect() }
            }
        }
        monitor.start(queue: .main)
        #if os(macOS)
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.scheduleReconnect() }
        }
        #endif
    }

    /// Even wachten: na het wakker worden komen er vaak een paar netwerkwisselingen achter elkaar.
    private func scheduleReconnect() {
        reconnectTask?.cancel()
        reconnectTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard let self, !Task.isCancelled else { return }
            #if os(iOS)
            // Op de achtergrond niet; bij openen verbindt `becameActive` opnieuw.
            guard UIApplication.shared.applicationState != .background else { return }
            #endif
            for a in self.readyAccounts { await self.store(a.id).reconnect() }
            if self.calendar.isStale(after: 120) { await self.calendar.load(force: true) }
        }
    }

    @ObservationIgnored private var ticker: Task<Void, Never>?

    /// Elke minuut: snoozes die aflopen terughalen. Elke vijf minuten de inbox (als er intussen
    /// niets binnenkwam) en elke tien minuten de agenda.
    private func startTicking() {
        ticker?.cancel()
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(60))
                guard let self, !Task.isCancelled else { return }
                for a in self.readyAccounts {
                    await self.store(a.id).wakeSnoozed()
                    await self.store(a.id).checkInboxIfStale(after: 300)
                }
                if self.calendar.isStale(after: 600) { await self.calendar.load(force: true) }
            }
        }
    }

    /// App komt weer naar voren: alle accounts bijwerken.
    func becameActive() async {
        guard !needsOnboarding else { return }
        await withTaskGroup(of: Void.self) { group in
            for a in readyAccounts {
                let s = store(a.id)
                s.startWatching()
                s.armQueue()
                group.addTask { @MainActor in await s.refreshAll() }
            }
            if calendar.isStale(after: 120) {
                group.addTask { @MainActor in await self.calendar.load(force: true) }
            }
        }
    }

    /// Verstuurt mail in de bedenktijd meteen; bij afsluiten of naar de achtergrond gaan.
    func sendPendingNow() async {
        for s in stores.values { await s.queue.flush(skipUndo: true) }
    }

    var hasPendingSends: Bool { stores.values.contains { $0.outbox.contains { $0.isImmediate && !$0.isHeld } } }

    private func profileChanged() async {
        calendar.restore()
        await calendar.load(force: true)
    }

    /// Na het wijzigen van één account: dat account opnieuw verbinden.
    func applyNewSettings(for id: String? = nil) async {
        let target = id ?? activeAccountID
        await store(target).reset()
        calendar.restore()
        await start()
    }

    // MARK: - Opstellen

    func compose(_ ctx: ComposeContext = ComposeContext()) {
        var ctx = ctx
        if ctx.accountID == nil { ctx.accountID = activeAccountID }
        if ctx.body.isEmpty && ctx.html == nil { ctx.body = signature(for: ctx.accountID) }
        composing = ctx
    }

    func reply(to m: MessageSummary, parsed: ParsedMessage, all: Bool) {
        let primary = parsed.replyTo.isEmpty ? parsed.from : parsed.replyTo
        var cc: [EmailAddress] = []
        if all {
            // Geen van je eigen adressen (ook een oud alias) in Cc.
            cc = (parsed.to + parsed.cc).filter { !account.isMine($0.address) && !primary.map { $0.address.lowercased() }.contains($0.address.lowercased()) }
        }
        var refs = parsed.references
        if let id = parsed.messageID { refs.append(id) }
        composing = ComposeContext(
            to: primary,
            cc: cc,
            subject: MessageBuilder.replySubject(parsed.subject),
            body: signatureBlock + MessageBuilder.quotedReplyBody(original: parsed),
            html: "<br>" + HTMLCompose.fromPlain(signatureBlock) + "<br><br>"
                + HTMLCompose.quote(attribution: MessageBuilder.replyAttribution(original: parsed), html: Self.quotable(parsed)),
            inReplyTo: parsed.messageID,
            references: refs
        )
    }

    func forward(_ parsed: ParsedMessage) {
        let f = DateFormatter()
        f.dateStyle = .long
        f.timeStyle = .short
        f.locale = Locale(identifier: "nl_NL")
        let header = """


        ---------- Doorgestuurd bericht ----------
        Van: \(parsed.from.map(\.headerValue).joined(separator: ", "))
        Datum: \(parsed.date.map(f.string(from:)) ?? "")
        Onderwerp: \(parsed.subject)
        Aan: \(parsed.to.map(\.headerValue).joined(separator: ", "))


        """
        composing = ComposeContext(
            subject: MessageBuilder.forwardSubject(parsed.subject),
            body: signatureBlock + header + (parsed.plainText ?? parsed.html.map(HTMLText.toPlain) ?? ""),
            html: "<br>" + HTMLCompose.fromPlain(signatureBlock + header) + Self.quotable(parsed),
            attachments: parsed.visibleAttachments.map { ComposeAttachment(filename: $0.filename, mimeType: $0.mimeType, data: $0.data) }
        )
    }

    /// Het origineel als HTML om te citeren. Een mail met cid:-plaatjes wordt platte tekst
    /// (die plaatjes kan de editor niet tonen en zouden in je antwoord kapotgaan).
    static func quotable(_ parsed: ParsedMessage) -> String {
        if let html = parsed.html, !html.lowercased().contains("cid:") { return HTMLCompose.bodyFragment(html) }
        return HTMLCompose.fromPlain(parsed.plainText ?? parsed.html.map(HTMLText.toPlain) ?? "")
    }

    var signatureBlock: String { signature(for: activeAccountID) }

    func signature(for id: String?) -> String {
        let a = accounts.first { $0.id == id } ?? account
        return a.signature.isEmpty ? "" : "\n\n-- \n" + a.signature
    }
}

enum EventMailKind { case reply, replyAll, forward }

struct ComposeAttachment: Identifiable, Hashable {
    var id = UUID()
    var filename: String
    var mimeType: String
    var data: [UInt8]
}

struct ComposeContext: Identifiable, Hashable {
    var id = UUID()
    var to: [EmailAddress] = []
    var cc: [EmailAddress] = []
    var bcc: [EmailAddress] = []
    var subject: String = ""
    var body: String = ""
    /// Opgemaakte begininhoud; nil = maak HTML van `body`.
    var html: String?
    var inReplyTo: String?
    var references: [String] = []
    var attachments: [ComposeAttachment] = []
    /// Account waarvan het bericht vertrekt (id); nil = het actieve account.
    var accountID: String?
}
