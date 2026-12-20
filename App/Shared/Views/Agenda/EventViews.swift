import SwiftUI
import MailtijdKit

/// Detail van één afspraak, zoals in Outlook: bekijken, en met "Bewerken" (linksboven)
/// in hetzelfde scherm aanpassen. Genodigden staan rechts (in een venster) of onderaan,
/// gegroepeerd op antwoord. Als genodigde antwoord je direct, met een bericht of zonder
/// mail, en je kunt de organisator of iedereen mailen of de afspraak doorsturen.
struct EventDetailView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    let occurrence: EventOccurrence
    /// Na bewerken staat de nieuwe versie in de store; anders de meegegeven.
    private var live: EventOccurrence {
        app.calendar.occurrences.first { $0.id == occurrence.id }
            ?? app.calendar.occurrences.first { $0.event.uid == occurrence.event.uid && Calendar.current.isDate($0.start, inSameDayAs: occurrence.start) }
            ?? occurrence
    }
    /// In het rechterdeel van de split view in plaats van als sheet.
    var inline = false
    /// In een eigen venster (Mac, na dubbelklik).
    var windowed = false
    #if os(macOS)
    @Environment(\.dismissWindow) private var dismissWindow
    #endif
    @State private var proposing = false
    @State private var editing = false
    @State private var showingDeleteDialog = false
    @State private var errorMessage: String? = nil
    @State private var noteFor: Attendee.Status? = nil
    @State private var busy = false
    @State private var wide = false

    private var remoteCalendar: RemoteCalendar? { app.calendar.calendar(live.calendarID) }
    private var color: Color { Color(hex: remoteCalendar?.colorHex) ?? .accentColor }
    private var readOnly: Bool { remoteCalendar?.readOnly ?? false }
    private var isRecurring: Bool { app.calendar.isRecurring(live) }
    private var event: CalendarEvent { live.event }
    /// Vergaderlink van deze afspraak, met de herkende dienst voor de knoptekst.
    private var meetingLink: MeetingLink? { event.meetingLink }
    private var hasPeople: Bool { event.organizer != nil || !event.attendees.isEmpty }

    private var isParticipant: Bool {
        guard !app.account.email.isEmpty, !app.calendar.isOrganizer(event) else { return false }
        return event.attendees.contains { app.account.isMine($0.address.address) }
    }

    private var myStatus: Attendee.Status? {
        event.attendees.first { app.account.isMine($0.address.address) }?.status
    }

    private static let nl = Locale(identifier: "nl_NL")

    var body: some View {
        if editing {
            EventEditorView(occurrence: live, day: live.start, embedded: true) { editing = false }
        } else {
            NavigationStack {
                Group {
                    if windowed && wide && hasPeople {
                        HStack(spacing: 0) {
                            details
                            Divider()
                            ScrollView {
                                AttendeePanel(event: event)
                                    .padding(16)
                            }
                            .frame(width: 260)
                        }
                    } else {
                        details
                    }
                }
                .onGeometryChange(for: Bool.self) { $0.size.width > 620 } action: { wide = $0 }
                .navigationTitle(windowed ? event.summary : "Afspraak")
                .toolbar { toolbar }
                .sheet(isPresented: $proposing) { ProposeTimeView(occurrence: live) }
                .sheet(item: $noteFor) { status in
                    ResponseNoteView(status: status, summary: event.summary) { text in
                        send(status, .note(text))
                    }
                }
                .confirmationDialog("Verwijder terugkerende afspraak", isPresented: $showingDeleteDialog) {
                    Button("Alleen deze") { delete(onlyThis: true) }
                    Button("Hele reeks", role: .destructive) { delete(onlyThis: false) }
                    Button("Annuleer", role: .cancel) {}
                }
            }
            .macSheetSize(enabled: !inline && !windowed)
        }
    }

    // MARK: - Linkerdeel

    private var details: some View {
        List {
            if isParticipant { responseSection }
            Section {
                Text(event.summary)
                    .font(.title2.bold())
                Text(live.start.formatted(.dateTime.weekday(.wide).day().month(.wide).year().locale(Self.nl)))
                    .foregroundStyle(.secondary)
                Text(Fmt.timeRange(live))
                if let cal = remoteCalendar {
                    HStack(spacing: 6) {
                        Circle().fill(color).frame(width: 10, height: 10)
                        Text(cal.name)
                    }
                }
                if let link = meetingLink {
                    Button {
                        openURL(link.url)
                    } label: {
                        Label(link.service.knopNaam.map { "Deelnemen aan \($0)" } ?? "Deelnemen", systemImage: "video.fill")
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(color)
                }
                if let location = event.location, !location.isEmpty {
                    Label(location, systemImage: "mappin.and.ellipse")
                }
            }
            if let notes = event.notes, !notes.isEmpty {
                Section("Notities") {
                    Text(notes).textSelection(.enabled)
                }
            }
            if hasPeople && !(windowed && wide) {
                Section {
                    AttendeePanel(event: event)
                }
            }
            if let errorMessage {
                Section {
                    Text(errorMessage).foregroundStyle(.red)
                }
            }
        }
    }

    /// Bovenaan, zoals Outlook: van wie de uitnodiging is, jouw antwoord, en de knoppen.
    private var responseSection: some View {
        Section {
            if let organizer = event.organizer {
                HStack(spacing: 10) {
                    Avatar(address: organizer, size: 30)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Uitnodiging van \(organizer.displayName)")
                        Text(Self.statusText(myStatus)).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { responseButtons(icons: true) }
                HStack(spacing: 6) { responseButtons(icons: false) }
                VStack(alignment: .leading, spacing: 6) { responseButtons(icons: false) }
            }
            .disabled(busy)
            if event.organizer != nil {
                Button("Stel ander tijdstip voor…") { proposing = true }
                    .buttonStyle(.borderless)
            }
        }
    }

    @ViewBuilder
    private func responseButtons(icons: Bool) -> some View {
        responseButton(.accepted, "Accepteer", icons ? "checkmark" : nil)
        responseButton(.tentative, "Misschien", icons ? "questionmark" : nil)
        responseButton(.declined, "Weiger", icons ? "xmark" : nil)
    }

    private func responseButton(_ status: Attendee.Status, _ title: String, _ icon: String?) -> some View {
        Menu {
            Button("Antwoord nu verzenden") { send(status, .send) }
            Button("Met een bericht…") { noteFor = status }
            Button("Geen antwoord verzenden") { send(status, .silent) }
        } label: {
            if let icon { Label(title, systemImage: icon) } else { Text(title) }
        } primaryAction: {
            send(status, .send)
        }
        .menuStyle(.button)
        .buttonStyle(.bordered)
        .tint(myStatus == status ? Self.tint(status) : nil)
        .fixedSize()
    }

    static func statusText(_ s: Attendee.Status?) -> String {
        switch s {
        case .accepted: "Je hebt geaccepteerd"
        case .tentative: "Je hebt voorlopig geaccepteerd"
        case .declined: "Je hebt geweigerd"
        default: "Je hebt nog niet geantwoord"
        }
    }

    static func tint(_ s: Attendee.Status) -> Color {
        switch s {
        case .accepted: .green
        case .declined: .red
        case .tentative: .orange
        default: .gray
        }
    }

    // MARK: - Toolbar

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        // Een venster sluit je met het rode bolletje of ⌘W.
        if inline && !windowed {
            ToolbarItem(placement: .cancellationAction) {
                Button { app.selectedEvent = nil } label: { Label("Sluit", systemImage: "xmark") }
                    .keyboardShortcut(.escape, modifiers: [])
            }
        }
        if !inline && !windowed {
            ToolbarItem(placement: .cancellationAction) {
                Button("Gereed") { dismiss() }
            }
        }
        if !readOnly {
            ToolbarItem(placement: windowed ? .navigation : .primaryAction) {
                Button { editing = true } label: { Label("Bewerken", systemImage: "pencil") }
                    .labelStyle(.titleAndIcon)
                    .keyboardShortcut("e", modifiers: .command)
            }
        }
        if hasPeople {
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    Button("Beantwoorden") { app.composeAbout(live, kind: .reply) }
                        .disabled(event.organizer == nil || app.calendar.isOrganizer(event))
                    Button("Allen beantwoorden") { app.composeAbout(live, kind: .replyAll) }
                    Divider()
                    Button("Doorsturen") { app.composeAbout(live, kind: .forward) }
                } label: {
                    Label("Mail", systemImage: "arrowshape.turn.up.left")
                }
            }
        }
        if !readOnly {
            ToolbarItem(placement: .destructiveAction) {
                Button(role: .destructive) {
                    if isRecurring { showingDeleteDialog = true } else { delete(onlyThis: false) }
                } label: { Label("Verwijder", systemImage: "trash") }
            }
        }
    }

    // MARK: - Acties

    private func send(_ status: Attendee.Status, _ mode: AppModel.ReplyMode) {
        busy = true
        Task {
            defer { busy = false }
            do {
                try await app.respond(to: live, status: status, mode: mode)
                errorMessage = nil
            } catch {
                errorMessage = CalendarStore.describe(error)
            }
        }
    }

    private func delete(onlyThis: Bool) {
        Task {
            do {
                try await app.calendar.delete(live, onlyThis: onlyThis)
                if windowed {
                    #if os(macOS)
                    dismissWindow(id: "event", value: occurrence.id)
                    #endif
                } else if inline { app.selectedEvent = nil } else { dismiss() }
            } catch {
                errorMessage = CalendarStore.describe(error)
            }
        }
    }
}

extension Attendee.Status: @retroactive Identifiable {
    public var id: String { rawValue }
}

/// Genodigden zoals in Outlook: organisator bovenaan, daarna per antwoord gegroepeerd.
struct AttendeePanel: View {
    let event: CalendarEvent

    private var others: [Attendee] {
        let org = event.organizer?.address ?? ""
        return event.attendees.filter { $0.address.address.caseInsensitiveCompare(org) != .orderedSame }
    }

    private var groups: [(title: String, status: Attendee.Status, people: [Attendee])] {
        let order: [(String, Attendee.Status)] = [("Geaccepteerd", .accepted), ("Voorlopig", .tentative),
                                                  ("Geweigerd", .declined), ("Geen antwoord", .needsAction)]
        return order.compactMap { title, status in
            let people = others.filter { status == .needsAction ? ![.accepted, .tentative, .declined].contains($0.status) : $0.status == status }
            return people.isEmpty ? nil : (title, status, people)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Genodigden (\(others.count + (event.organizer == nil ? 0 : 1)))")
                .font(.headline)
            if let org = event.organizer {
                group("Organisator") { row(org, status: nil, optional: false) }
            }
            ForEach(groups, id: \.status) { g in
                group("\(g.title) (\(g.people.count))") {
                    ForEach(g.people, id: \.address.address) { a in
                        row(a.address, status: a.status, optional: a.isOptional)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func group<C: View>(_ title: String, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            content()
        }
    }

    private func row(_ a: EmailAddress, status: Attendee.Status?, optional: Bool) -> some View {
        HStack(spacing: 8) {
            ZStack(alignment: .bottomTrailing) {
                Avatar(address: a, size: 26)
                if let status, let icon = Self.icon(status) {
                    Image(systemName: icon)
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(.white)
                        .padding(2)
                        .background(Circle().fill(EventDetailView.tint(status)))
                        .offset(x: 3, y: 3)
                }
            }
            VStack(alignment: .leading, spacing: 0) {
                Text(a.displayName).lineLimit(1)
                Text(optional ? "\(a.address) · optioneel" : a.address)
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
        }
        .textSelection(.enabled)
        .help(a.address)
    }

    private static func icon(_ s: Attendee.Status) -> String? {
        switch s {
        case .accepted: "checkmark"
        case .declined: "xmark"
        case .tentative: "questionmark"
        default: nil
        }
    }
}

/// Antwoorden met een bericht aan de organisator (Outlook: "Opmerkingen bewerken voor verzenden").
struct ResponseNoteView: View {
    @Environment(\.dismiss) private var dismiss
    let status: Attendee.Status
    let summary: String
    let onSend: (String) -> Void
    @State private var text = ""

    private var title: String {
        switch status {
        case .accepted: "Accepteer met bericht"
        case .tentative: "Misschien, met bericht"
        default: "Weiger met bericht"
        }
    }

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 8) {
                Text(summary).font(.headline)
                TextEditor(text: $text)
                    .font(.body)
                    .frame(minHeight: 140)
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(.quaternary))
            }
            .padding()
            .navigationTitle(title)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Annuleer") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Verstuur") { onSend(text.trimmingCharacters(in: .whitespacesAndNewlines)); dismiss() }
                }
            }
        }
        .macSheetSize(minHeight: 300)
    }
}

/// Editor voor een nieuwe of bestaande afspraak. Bewaren bouwt een EventDraft
/// en roept create of update aan op de CalendarStore.
struct EventEditorView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss

    let occurrence: EventOccurrence?
    let day: Date

    @State private var title = ""
    @State private var location = ""
    @State private var notes = ""
    @State private var isAllDay = false
    @State private var start = Date()
    @State private var end = Date()
    @State private var recurrence: String? = nil
    @State private var alarmMinutes: Int? = nil
    @State private var calendarID = ""
    @State private var errorMessage: String? = nil
    @State private var attendees: [EmailAddress] = []
    @State private var attendeeText = ""
    @State private var meetingURL = ""
    @State private var meetingProviderName: String?
    @State private var creatingLink = false
    @State private var saving = false

    /// In het detailscherm zelf (Bewerken) in plaats van als apart blad.
    var embedded = false
    var onDone: (() -> Void)? = nil

    init(occurrence: EventOccurrence?, day: Date, embedded: Bool = false, onDone: (() -> Void)? = nil) {
        self.occurrence = occurrence
        self.day = day
        self.embedded = embedded
        self.onDone = onDone
        let cal = Calendar.current
        if let o = occurrence {
            _title = State(initialValue: o.event.summary)
            _location = State(initialValue: o.event.location ?? "")
            _notes = State(initialValue: o.event.notes ?? "")
            _isAllDay = State(initialValue: o.event.isAllDay)
            _start = State(initialValue: o.start)
            _end = State(initialValue: o.end)
            _recurrence = State(initialValue: o.event.rrule?.raw)
            _calendarID = State(initialValue: o.calendarID)
            _attendees = State(initialValue: o.event.attendees.map(\.address).filter { $0.address.caseInsensitiveCompare(o.event.organizer?.address ?? "") != .orderedSame })
            _meetingURL = State(initialValue: o.event.url?.absoluteString ?? "")
        } else {
            // Nieuw: vandaag op het eerstvolgende hele uur, anders 09:00; duur 1 uur.
            let start: Date
            if cal.isDateInToday(day) {
                var comps = cal.dateComponents([.year, .month, .day, .hour], from: Date())
                comps.hour = (comps.hour ?? 0) + 1
                let candidate = cal.date(from: comps) ?? day
                start = cal.isDate(candidate, inSameDayAs: day)
                    ? candidate
                    : (cal.date(bySettingHour: 9, minute: 0, second: 0, of: day) ?? day)
            } else {
                start = cal.date(bySettingHour: 9, minute: 0, second: 0, of: day) ?? day
            }
            _start = State(initialValue: start)
            _end = State(initialValue: start.addingTimeInterval(3600))
        }
    }

    private var writableCalendars: [RemoteCalendar] {
        app.calendar.visibleCalendars.filter { !$0.readOnly }
    }

    private var canSave: Bool {
        !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && end > start && !saving
    }

    /// Andermans afspraak: genodigden niet wijzigen (dat mag alleen de organisator).
    private var peopleLocked: Bool {
        guard let o = occurrence?.event, o.organizer != nil else { return false }
        return !app.calendar.isOrganizer(o)
    }

    private var suggestions: [EmailAddress] {
        app.addressSuggestions(for: attendeeText, excluding: attendees.map(\.address))
    }

    private func addAttendee(_ a: EmailAddress) {
        guard !attendees.contains(where: { $0.address.caseInsensitiveCompare(a.address) == .orderedSame }) else { return }
        attendees.append(a)
        attendeeText = ""
    }

    /// Getypte adressen (komma, puntkomma of Return) als genodigden toevoegen.
    private func commitTyped() {
        for a in AddressParser.parseList(attendeeText.replacingOccurrences(of: ";", with: ",")) { addAttendee(a) }
    }

    private var peopleSection: some View {
        Section {
            ForEach(attendees, id: \.address) { a in
                HStack {
                    Avatar(address: a, size: 24)
                    VStack(alignment: .leading, spacing: 0) {
                        Text(a.displayName)
                        if a.name != nil { Text(a.address).font(.caption).foregroundStyle(.secondary) }
                    }
                    Spacer()
                    if !peopleLocked {
                        Button { attendees.removeAll { $0.address == a.address } } label: { Image(systemName: "xmark.circle.fill") }
                            .buttonStyle(.borderless)
                            .accessibilityLabel("Verwijder \(a.displayName)")
                    }
                }
            }
            if !peopleLocked {
                TextField("Nodig iemand uit (naam of e-mailadres)", text: $attendeeText).formTextField()
                    .onSubmit { commitTyped() }
                    .onChange(of: attendeeText) { _, t in if t.hasSuffix(",") || t.hasSuffix(";") { commitTyped() } }
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    .keyboardType(.emailAddress)
                    #endif
                ForEach(suggestions, id: \.address) { s in
                    Button { addAttendee(s) } label: {
                        HStack {
                            Avatar(address: s, size: 24)
                            VStack(alignment: .leading, spacing: 0) {
                                Text(s.displayName)
                                Text(s.address).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
        } header: {
            Text("Genodigden")
        } footer: {
            if !attendees.isEmpty && !peopleLocked {
                Text("Bij bewaren krijgen zij een uitnodiging van \(app.account.email).")
            }
        }
    }

    private var meetingSection: some View {
        Section("Online vergadering") {
            if let url = URL(string: meetingURL), !meetingURL.isEmpty {
                HStack {
                    Image(systemName: "video")
                    Link(meetingURL, destination: url).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Button { meetingURL = ""; meetingProviderName = nil } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("Vergaderlink weghalen")
                }
            } else if creatingLink {
                HStack { ProgressView().controlSize(.small); Text("Link maken…") }
            } else if let first = app.account.meetingProviders.first {
                Menu {
                    ForEach(app.account.meetingProviders) { p in
                        Button(p.name) { makeLink(p) }
                    }
                } label: {
                    Label("Voeg \(first.name)-link toe", systemImage: "video.badge.plus")
                } primaryAction: {
                    makeLink(first)
                }
                .fixedSize()
            }
        }
    }

    private func makeLink(_ p: MeetingProvider) {
        creatingLink = true
        Task {
            defer { creatingLink = false }
            do {
                meetingURL = try await MeetingLinkFactory.create(p, title: title, account: app.account).absoluteString
                meetingProviderName = p.name
                errorMessage = nil
            } catch let e as MeetingLinkError {
                errorMessage = e.description
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    var body: some View {
        NavigationStack {
            AdaptiveForm {
                Section {
                    TextField("Titel", text: $title).formTextField()
                    TextField("Locatie", text: $location).formTextField()
                    Toggle("Hele dag", isOn: $isAllDay)
                    DatePicker("Begin", selection: $start,
                               displayedComponents: isAllDay ? [.date] : [.date, .hourAndMinute])
                        .onChange(of: start) { oldValue, newValue in
                            // Eind schuift mee, met dezelfde duur.
                            end = newValue.addingTimeInterval(end.timeIntervalSince(oldValue))
                        }
                    DatePicker("Eind", selection: $end,
                               displayedComponents: isAllDay ? [.date] : [.date, .hourAndMinute])
                }
                Section {
                    Picker("Herhaling", selection: $recurrence) {
                        Text("Nooit").tag(nil as String?)
                        Text("Elke dag").tag("FREQ=DAILY" as String?)
                        Text("Elke werkdag").tag("FREQ=WEEKLY;BYDAY=MO,TU,WE,TH,FR" as String?)
                        Text("Elke week").tag("FREQ=WEEKLY" as String?)
                        Text("Elke maand").tag("FREQ=MONTHLY" as String?)
                        Text("Elk jaar").tag("FREQ=YEARLY" as String?)
                    }
                    Picker("Melding", selection: $alarmMinutes) {
                        Text("Geen").tag(nil as Int?)
                        Text("5 minuten vooraf").tag(5 as Int?)
                        Text("10 minuten vooraf").tag(10 as Int?)
                        Text("15 minuten vooraf").tag(15 as Int?)
                        Text("30 minuten vooraf").tag(30 as Int?)
                        Text("60 minuten vooraf").tag(60 as Int?)
                    }
                }
                if occurrence == nil {
                    Section {
                        Picker("Agenda", selection: $calendarID) {
                            ForEach(writableCalendars) { cal in
                                Text(cal.name).tag(cal.id)
                            }
                        }
                    }
                }
                peopleSection
                meetingSection
                Section("Notities") {
                    TextField("Notities", text: $notes, axis: .vertical).formTextField()
                }
                if let errorMessage {
                    Section {
                        Text(errorMessage)
                            .foregroundStyle(.red)
                    }
                }
            }
            .leadingFields()
            .navigationTitle(occurrence == nil ? "Nieuwe afspraak" : "Bewerk afspraak")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Annuleer") { close() }
                        .keyboardShortcut(.escape, modifiers: [])
                }
                ToolbarItem(placement: .primaryAction) {
                    Button("Bewaar") { save() }
                        .disabled(!canSave)
                }
            }
            .task {
                if occurrence == nil && calendarID.isEmpty {
                    calendarID = app.calendar.defaultCalendarID ?? ""
                }
            }
        }
        .macSheetSize(minHeight: 560, enabled: !embedded)
    }

    private func close() {
        if embedded { onDone?() } else { dismiss() }
    }

    private func save() {
        commitTyped()
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        var trimmedLocation = location.trimmingCharacters(in: .whitespacesAndNewlines)
        var trimmedNotes = notes.trimmingCharacters(in: .whitespacesAndNewlines)
        // De link ook in de beschrijving: zo zien genodigden in Outlook of Gmail hem ook.
        if !meetingURL.isEmpty && !trimmedNotes.contains(meetingURL) {
            trimmedNotes += (trimmedNotes.isEmpty ? "" : "\n\n") + "Deelnemen: " + meetingURL
        }
        if trimmedLocation.isEmpty, let name = meetingProviderName { trimmedLocation = name }
        let draft = EventDraft(
            summary: trimmedTitle,
            location: trimmedLocation.isEmpty ? nil : trimmedLocation,
            notes: trimmedNotes.isEmpty ? nil : trimmedNotes,
            start: start,
            end: end,
            isAllDay: isAllDay,
            timeZone: .current,
            rrule: recurrence,
            alarmMinutesBefore: alarmMinutes,
            attendees: peopleLocked ? nil : attendees,
            organizer: attendees.isEmpty || peopleLocked ? nil : app.account.fromAddress,
            meetingURL: meetingURL
        )
        saving = true
        Task {
            defer { saving = false }
            do {
                if let occurrence {
                    try await app.calendar.update(occurrence, with: draft)
                } else {
                    guard !calendarID.isEmpty else {
                        errorMessage = "Er is geen agenda om de afspraak in op te slaan."
                        return
                    }
                    try await app.calendar.create(draft, in: calendarID)
                }
                close()
            } catch {
                errorMessage = CalendarStore.describe(error)
            }
        }
    }
}

/// Een ander tijdstip voorstellen aan de organisator.
struct ProposeTimeView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let occurrence: EventOccurrence
    @State private var start: Date
    @State private var end: Date
    @State private var note = ""
    @State private var sending = false
    @State private var error: String?

    init(occurrence: EventOccurrence) {
        self.occurrence = occurrence
        _start = State(initialValue: occurrence.start)
        _end = State(initialValue: occurrence.end)
    }

    var body: some View {
        NavigationStack {
            AdaptiveForm {
                Section {
                    DatePicker("Begin", selection: $start)
                    DatePicker("Eind", selection: $end, in: start...)
                } header: {
                    Text("Nieuw tijdstip")
                } footer: {
                    Text("Gaat als voorstel naar \(occurrence.event.organizer?.displayName ?? "de organisator"). Outlook toont het als voorgesteld tijdstip; andere agenda's krijgen het als mail.")
                }
                Section("Toelichting") {
                    TextField("Bijvoorbeeld: kan het een uur later?", text: $note, axis: .vertical)
                        .lineLimit(2...5)
                        .formTextField()
                }
                if let error {
                    Section { Text(error).foregroundStyle(.red) }
                }
            }
            .navigationTitle("Ander tijdstip voorstellen")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Annuleer") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Verstuur voorstel") {
                        sending = true
                        Task {
                            do {
                                try await app.proposeTime(for: occurrence, start: start, end: end, note: note)
                                dismiss()
                            } catch {
                                self.error = error.localizedDescription
                                sending = false
                            }
                        }
                    }
                    .disabled(sending || end <= start)
                }
            }
            .onChange(of: start) { old, new in end = end.addingTimeInterval(new.timeIntervalSince(old)) }
        }
        .macSheetSize(minWidth: 440, minHeight: 340)
    }
}
