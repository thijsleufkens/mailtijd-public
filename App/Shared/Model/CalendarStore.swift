import Foundation
import Observation
import MailtijdKit

/// Een afspraak zoals hij op de server staat (voor wijzigen/verwijderen).
struct StoredEvent: Hashable, Codable {
    var calendarID: String
    var url: URL
    var etag: String?
    var ics: String
    var events: [CalendarEvent] = []

    /// `events` volgt uit `ics` en gaat niet mee naar schijf.
    enum CodingKeys: CodingKey { case calendarID, url, etag, ics }
}

/// Lokale kopie van de agenda, zodat hij meteen en offline te zien is.
struct CalendarSnapshot: Codable {
    var calendars: [RemoteCalendar]
    var events: [StoredEvent]
}

@Observable
final class CalendarStore {
    var calendars: [RemoteCalendar] = []
    var occurrences: [EventOccurrence] = []
    var isLoading = false
    var lastError: String?
    private typealias Period = (from: Date, to: Date)
    /// Wat er geladen is: altijd de weken rond vandaag (Vandaag, herinneringen), plus de weken
    /// rond `focus` als je verder weg kijkt.
    @ObservationIgnored private var loaded: [Period] = []
    /// De dag die de agenda toont; verversen na een wijziging houdt die periode in beeld.
    @ObservationIgnored private var focus = Date()
    @ObservationIgnored private var lastLoad = Date.distantPast
    /// Telt laadbeurten; een antwoord op een oudere beurt (of van een ander profiel) telt niet meer.
    @ObservationIgnored private var generation = 0
    private var stored: [String: StoredEvent] = [:]   // sleutel: uid
    private let account: () -> AccountSettings

    init(account: @escaping () -> AccountSettings) {
        self.account = account
    }

    private var client: CalDAVClient? {
        let acc = account()
        guard acc.hasCalendar, let url = URL(string: acc.caldavURL), let pw = Keychain.password(.calendar, account: acc.id) else { return nil }
        return CalDAVClient(baseURL: url, credentials: MailCredentials(username: acc.caldavUsername, password: pw))
    }

    var visibleCalendars: [RemoteCalendar] {
        let hidden = account().hiddenCalendars
        return calendars.filter { !hidden.contains($0.id) }
    }

    func calendar(_ id: String) -> RemoteCalendar? { calendars.first { $0.id == id } }

    /// Gevonden agendamap, met het account waar hij bij hoort.
    @ObservationIgnored private var home: (key: String, url: URL)?
    private var homeKey: String { [account().id, account().caldavURL, account().caldavUsername].joined(separator: "|") }

    private func fetchCalendars(_ client: CalDAVClient) async throws -> [RemoteCalendar] {
        let key = homeKey
        let url: URL
        if let home, home.key == key { url = home.url } else {
            url = try await client.discoverCalendarHome()
            home = (key, url)
        }
        return try await client.listCalendars(home: url).sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// 2 weken terug tot 8 weken vooruit.
    private static func period(around date: Date) -> Period {
        let cal = Calendar.current
        let day = cal.startOfDay(for: date)
        return (cal.date(byAdding: .day, value: -14, to: day)!, cal.date(byAdding: .day, value: 56, to: day)!)
    }

    private static func covers(_ p: Period, _ date: Date) -> Bool {
        p.from <= date.addingTimeInterval(-7 * 86400) && p.to >= date.addingTimeInterval(28 * 86400)
    }

    func isStale(after seconds: TimeInterval) -> Bool { Date().timeIntervalSince(lastLoad) > seconds }

    /// Toont de lokale kopie van het huidige agenda-account (of niets als dat er niet is).
    func restore() {
        generation += 1
        isLoading = false
        loaded = []
        lastLoad = .distantPast
        focus = Date()
        let acc = account()
        guard acc.hasCalendar, let snapshot = DiskCache(account: acc.id).loadCalendar() else {
            calendars = []
            stored = [:]
            occurrences = []
            return
        }
        calendars = snapshot.calendars
        stored = [:]
        for var e in snapshot.events {
            e.events = ICalendarDocument.events(from: e.ics)
            if let uid = e.events.first?.uid { stored[uid] = e }
        }
        occurrences = expand([Self.period(around: focus)])
    }

    private func expand(_ periods: [Period]) -> [EventOccurrence] {
        let visible = Set(visibleCalendars.map(\.id))
        var seen = Set<String>()
        var all: [EventOccurrence] = []
        for s in stored.values where visible.contains(s.calendarID) {
            for p in periods {
                all += EventExpander.expand(s.events, calendarID: s.calendarID, from: p.from, to: p.to).filter { seen.insert($0.id).inserted }
            }
        }
        return all.sorted { $0.start < $1.start }
    }

    /// Laadt de afspraken rond vandaag en rond `date` (standaard: de dag die de agenda toont).
    /// Zonder verbinding blijft staan wat er al was.
    func load(around date: Date? = nil, force: Bool = false) async {
        if let date { focus = date }
        if !force, loaded.contains(where: { Self.covers($0, focus) }), loaded.contains(where: { Self.covers($0, Date()) }) { return }
        guard let client else { return }
        let acc = account()
        var periods = [Self.period(around: Date())]
        if !Self.covers(periods[0], focus) { periods.append(Self.period(around: focus)) }

        generation += 1
        let mine = generation
        lastLoad = Date() // ook bij een fout: niet elke minuut opnieuw proberen
        isLoading = true
        defer { if mine == generation { isLoading = false } }
        var problem: String?
        do {
            let list = try await fetchCalendars(client)
            guard mine == generation else { return }
            calendars = list
        } catch {
            guard mine == generation else { return }
            lastError = Self.describe(error)
            return
        }
        var fresh: [String: StoredEvent] = [:]
        for c in visibleCalendars {
            do {
                for p in periods {
                    for r in try await client.events(in: c.url, from: p.from, to: p.to) {
                        let events = ICalendarDocument.events(from: r.ics)
                        guard let uid = events.first?.uid else { continue }
                        fresh[uid] = StoredEvent(calendarID: c.id, url: r.url, etag: r.etag, ics: r.ics, events: events)
                    }
                }
            } catch {
                problem = "\(c.name): \(Self.describe(error))"
                // Deze agenda houdt wat we al hadden, in plaats van leeg te lijken.
                for (uid, s) in stored where s.calendarID == c.id && fresh[uid] == nil { fresh[uid] = s }
            }
            guard mine == generation else { return }
        }
        stored = fresh
        occurrences = expand(periods)
        loaded = periods
        lastError = problem
        DiskCache(account: acc.id).saveCalendar(CalendarSnapshot(calendars: calendars, events: Array(fresh.values)))
        if acc.eventReminders {
            await Notifier.scheduleReminders(for: occurrences)
            // Start-melding voor online afspraken; niet voor uitnodigingen die je afwees.
            let alertable = occurrences.filter { o in
                !o.event.attendees.contains { acc.isMine($0.address.address) && $0.status == .declined }
            }
            await Notifier.scheduleMeetingAlerts(for: alertable)
        }
    }

    func occurrences(on day: Date) -> [EventOccurrence] {
        let cal = Calendar.current
        let start = cal.startOfDay(for: day)
        let end = cal.date(byAdding: .day, value: 1, to: start)!
        return occurrences.filter { $0.start < end && $0.end > start || ($0.start == start && $0.end == start) }
    }

    /// De eerstvolgende afspraak die nog moet beginnen of nu bezig is (geen hele-dag).
    func nextUp(now: Date = Date()) -> EventOccurrence? {
        occurrences.first { !$0.event.isAllDay && $0.end > now && $0.start < now.addingTimeInterval(12 * 3600) }
    }

    // MARK: - Wijzigen

    /// Mailt een iMIP-bericht (REQUEST/CANCEL) als de server dat niet zelf doet. Gezet door AppModel.
    var mailScheduling: ((_ method: String, _ ics: String, _ to: [EmailAddress], _ summary: String) async throws -> Void)?

    func create(_ draft: EventDraft, in calendarID: String) async throws {
        guard let client, let cal = calendar(calendarID) else { throw MailtijdError.noCalendar }
        let uid = UUID().uuidString
        let url = CalDAVClient.newEventURL(in: cal.url, uid: uid)
        let ics = ICalWriter.newEvent(draft, uid: uid)
        try await client.put(ics, at: url, etag: nil)
        try await inviteIfNeeded(draft.attendees ?? [], organizer: draft.organizer, url: url, sent: ics, summary: draft.summary)
        await load(force: true)
    }

    func update(_ occurrence: EventOccurrence, with draft: EventDraft) async throws {
        guard let client, let s = stored[occurrence.event.uid], let ics = ICalWriter.update(ics: s.ics, with: draft) else { throw MailtijdError.noCalendar }
        try await client.put(ics, at: s.url, etag: s.etag)
        // Alleen als jij organisator bent; anders is het jouw kopie van andermans afspraak.
        if isOrganizer(occurrence.event) {
            let now = ICalendarDocument.events(from: ics).first?.attendees.map(\.address) ?? []
            try await inviteIfNeeded(now, organizer: account().fromAddress, url: s.url, sent: ics, summary: draft.summary)
            // Wie eruit is gehaald krijgt een afzegging.
            let removed = occurrence.event.attendees.map(\.address).filter { old in !now.contains { $0.address.caseInsensitiveCompare(old.address) == .orderedSame } }
            if !removed.isEmpty, let cancel = ICalWriter.scheduling(ics: s.ics, method: "CANCEL"), !(try await serverHandlesScheduling(url: s.url)) {
                try await mailScheduling?("CANCEL", cancel, removed, draft.summary)
            }
        }
        await load(force: true)
    }

    func isOrganizer(_ e: CalendarEvent) -> Bool {
        guard let o = e.organizer?.address else { return false }
        return account().isMine(o)
    }

    /// Server stuurt uitnodigingen zelf (Nextcloud) → niets doen. Anders mailt Mailtijd ze.
    private func inviteIfNeeded(_ attendees: [EmailAddress], organizer: EmailAddress?, url: URL, sent: String, summary: String) async throws {
        let others = attendees.filter { !account().isMine($0.address) }
        guard !others.isEmpty, organizer != nil else { return }
        if try await serverHandlesScheduling(url: url) { return }
        let stored = (try? await client?.get(at: url)) ?? nil
        if let request = ICalWriter.scheduling(ics: stored ?? sent, method: "REQUEST") {
            try await mailScheduling?("REQUEST", request, others, summary)
        }
    }

    /// Kijkt aan SCHEDULE-STATUS of de server de genodigden zelf heeft gemaild.
    private func serverHandlesScheduling(url: URL) async throws -> Bool {
        guard let client, let ics = try await client.get(at: url) else { return false }
        return ICalWriter.serverScheduled(ics: ics)
    }

    /// Verwijdert de hele reeks, of alleen dit voorkomen.
    func delete(_ occurrence: EventOccurrence, onlyThis: Bool) async throws {
        guard let client, let s = stored[occurrence.event.uid] else { throw MailtijdError.noCalendar }
        if onlyThis, occurrence.event.rrule != nil || occurrence.event.recurrenceID != nil,
           let ics = ICalWriter.excludeOccurrence(ics: s.ics, originalStart: occurrence.originalStart) {
            try await client.put(ics, at: s.url, etag: s.etag)
        } else {
            try await client.delete(at: s.url, etag: s.etag)
            // Afzeggen bij de genodigden. Nextcloud doet dat zelf bij verwijderen; zat de
            // uitnodiging er niet in (geen SCHEDULE-STATUS), dan mailt Mailtijd de afzegging.
            let others = occurrence.event.attendees.map(\.address).filter { !account().isMine($0.address) }
            if isOrganizer(occurrence.event), !others.isEmpty, !ICalWriter.serverScheduled(ics: s.ics),
               let cancel = ICalWriter.scheduling(ics: s.ics, method: "CANCEL") {
                try await mailScheduling?("CANCEL", cancel, others, occurrence.event.summary)
            }
        }
        await load(force: true)
    }

    /// Jouw antwoord opslaan. Met `serverMails` false stuurt de server de organisator niets:
    /// tijdelijk SCHEDULE-AGENT=CLIENT op de organisator, daarna weer terug (RFC 6638).
    func respond(_ occurrence: EventOccurrence, status: Attendee.Status, serverMails: Bool = true) async throws {
        guard let client, let s = stored[occurrence.event.uid],
              let ics = ICalWriter.setParticipation(ics: s.ics, attendee: myAttendeeAddress(in: occurrence.event), status: status) else { throw MailtijdError.noCalendar }
        let wasClient = ICalWriter.organizerIsClientScheduled(ics: s.ics)
        if serverMails || wasClient {
            try await client.put(ics, at: s.url, etag: s.etag)
        } else if let quiet = ICalWriter.setOrganizerScheduleAgent(ics: ics, client: true) {
            let etag = try await client.put(quiet, at: s.url, etag: s.etag)
            if let back = ICalWriter.setOrganizerScheduleAgent(ics: quiet, client: false) {
                _ = try? await client.put(back, at: s.url, etag: etag)
            }
        } else {
            try await client.put(ics, at: s.url, etag: s.etag)
        }
        await load(force: true)
    }

    /// Mailt de server je antwoord naar de organisator? Niet als die op SCHEDULE-AGENT=CLIENT staat.
    func serverSendsReplies(for uid: String) -> Bool {
        guard let ics = stored[uid]?.ics else { return false }
        return !ICalWriter.organizerIsClientScheduled(ics: ics)
    }

    /// Het adres waarop jij in deze afspraak staat (ook een oud adres), anders je hoofdadres.
    func myAttendeeAddress(in e: CalendarEvent) -> String {
        e.attendees.map(\.address.address).first { account().isMine($0) } ?? account().email
    }

    /// Het agenda-object zoals het op de server staat.
    func storedICS(for uid: String) -> String? { stored[uid]?.ics }

    func isRecurring(_ o: EventOccurrence) -> Bool {
        stored[o.event.uid]?.events.contains { $0.rrule != nil } ?? false
    }

    /// Een uitnodiging uit een mail in de agenda zetten (met jouw antwoord).
    func importInvite(_ ics: String, status: Attendee.Status, into calendarID: String) async throws {
        guard let client, let cal = calendar(calendarID) else { throw MailtijdError.noCalendar }
        let events = ICalendarDocument.events(from: ics)
        guard let uid = events.first?.uid else { return }
        // Zonder METHOD, met jouw antwoord; de server stuurt zelf geen antwoord (dat doet de app).
        let invitedAs = events.first.map(myAttendeeAddress(in:)) ?? account().email
        guard let cleaned = ICalWriter.prepareImport(ics: ics, attendee: invitedAs, status: status) else { throw MailtijdError.noCalendar }
        if let existing = stored[uid] {
            try await client.put(cleaned, at: existing.url, etag: existing.etag)
        } else {
            let safe = uid.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? UUID().uuidString
            try await client.put(cleaned, at: cal.url.appendingPathComponent(safe + ".ics"), etag: nil)
        }
        await load(force: true)
    }

    var defaultCalendarID: String? {
        visibleCalendars.first { !$0.readOnly }?.id
    }

    static func describe(_ error: Error) -> String {
        switch error {
        case CalDAVError.unauthorized: return "Inloggen bij de agenda mislukt. Controleer de LOGIN-code en het app-wachtwoord."
        case CalDAVError.conflict: return "De afspraak is intussen elders gewijzigd. Ververs en probeer opnieuw."
        case CalDAVError.noCalendarHome: return "Geen agenda's gevonden op dit adres."
        case CalDAVError.badResponse(let c): return "De agendaserver gaf fout \(c)."
        case let e as MailtijdError: return e.description
        default: return error.localizedDescription
        }
    }
}
