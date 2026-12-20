import Foundation
import Observation
import MailtijdKit

/// Een afspraak zoals hij op de server staat (voor wijzigen/verwijderen).
struct StoredEvent: Hashable {
    var calendarID: String
    var url: URL
    var etag: String?
    var ics: String
    var events: [CalendarEvent]
}

@Observable
final class CalendarStore {
    var calendars: [RemoteCalendar] = []
    var occurrences: [EventOccurrence] = []
    var isLoading = false
    var lastError: String?
    /// Het venster dat nu geladen is.
    private(set) var window: (from: Date, to: Date)?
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

    private var homeURL: URL?

    func loadCalendars() async {
        guard let client else { return }
        do {
            let home: URL
            if let homeURL { home = homeURL } else {
                home = try await client.discoverCalendarHome()
                homeURL = home
            }
            calendars = try await client.listCalendars(home: home).sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            lastError = nil
        } catch {
            lastError = Self.describe(error)
        }
    }

    /// Laadt afspraken rond `date` (standaard: 2 weken terug tot 8 weken vooruit).
    func load(around date: Date = Date(), force: Bool = false) async {
        let cal = Calendar.current
        let from = cal.date(byAdding: .day, value: -14, to: cal.startOfDay(for: date))!
        let to = cal.date(byAdding: .day, value: 56, to: cal.startOfDay(for: date))!
        if !force, let w = window, w.from <= date.addingTimeInterval(-7 * 86400), w.to >= date.addingTimeInterval(28 * 86400) { return }
        guard let client else { return }
        if calendars.isEmpty { await loadCalendars() }
        isLoading = true
        defer { isLoading = false }
        var all: [EventOccurrence] = []
        var newStored: [String: StoredEvent] = [:]
        for c in visibleCalendars {
            do {
                let remote = try await client.events(in: c.url, from: from, to: to)
                for r in remote {
                    let events = ICalendarDocument.events(from: r.ics)
                    guard let uid = events.first?.uid else { continue }
                    newStored[uid] = StoredEvent(calendarID: c.id, url: r.url, etag: r.etag, ics: r.ics, events: events)
                    all += EventExpander.expand(events, calendarID: c.id, from: from, to: to)
                }
            } catch {
                lastError = "\(c.name): \(Self.describe(error))"
            }
        }
        stored = newStored
        occurrences = all.sorted { $0.start < $1.start }
        window = (from, to)
        if account().eventReminders {
            await Notifier.scheduleReminders(for: occurrences)
            // Start-melding voor online afspraken; niet voor uitnodigingen die je afwees.
            let alertable = occurrences.filter { o in
                !o.event.attendees.contains { account().isMine($0.address.address) && $0.status == .declined }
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
