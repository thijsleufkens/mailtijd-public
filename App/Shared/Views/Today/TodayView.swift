import SwiftUI
import MailtijdKit

/// Rustig overzicht van de dag, zoals "Vandaag" in Things: agenda, wat de mail-agent als
/// actie of afspraak zag, berichten uit snooze, belangrijke mail, gemarkeerde berichten en
/// groepen om op te ruimen. Klik op een bericht toont het rechts (Mac) of opent het (iPhone).
/// Niets verplaatst vanzelf: alles gaat pas na een klik.
struct TodayView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.openURL) private var openURL
    @Binding var focus: TodayFocus?
    @State private var hovered: String?
    @State private var snoozing: SnoozeRequest?
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var sizeClass
    #endif
    #if os(macOS)
    @State private var keyMonitor: Any?
    #endif

    /// Soort sectie: bepaalt welke knoppen een regel krijgt.
    enum Kind { case phishing, koud, actie, afspraak, snooze, belangrijk, opvolgen }

    /// Verdachte mail staat alleen bij de waarschuwing, niet ook in de andere secties.
    private var alles: [TodayItem] { app.todayInbox.filter { !$0.isPhishing && !app.isColdSales($0) } }
    private var koud: [TodayItem] { app.todayColdSales }
    private var verdacht: [TodayItem] { app.todayPhishing }
    private var agenda: [EventOccurrence] { app.calendar.occurrences(on: Date()) }
    private var nextMeeting: EventOccurrence? { app.calendar.nextUp() }

    private var actieNodig: [TodayItem] {
        alles.filter { $0.category == .actie && !$0.message.isAnswered }
    }
    private var afspraken: [TodayItem] {
        alles.filter { $0.category == .afspraak && !$0.message.isSeen }
    }
    private var terugUitSnooze: [TodayItem] { alles.filter(app.isReturnedFromSnooze) }
    private var belangrijk: [TodayItem] {
        let al = Set((actieNodig + afspraken + terugUitSnooze).map(\.id))
        return Array(alles.filter { item in
            !item.message.isSeen && !al.contains(item.id)
                && app.store(item.account).category(of: item.message) == .important
        }.prefix(15))
    }
    private var opvolgen: [TodayItem] { Array(alles.filter(\.message.isFlagged).prefix(8)) }

    var body: some View {
        let cleanups = app.todayCleanups
        let leeg = verdacht.isEmpty && koud.isEmpty && nextMeeting == nil && agenda.isEmpty && actieNodig.isEmpty && afspraken.isEmpty
            && terugUitSnooze.isEmpty && belangrijk.isEmpty && opvolgen.isEmpty && cleanups.isEmpty
        Group {
            #if os(iOS)
            // Een lijst, zodat je regels kunt wegvegen.
            List {
                Section {
                    VStack(alignment: .leading, spacing: 12) {
                        titleView
                        if sizeClass == .compact { profilePicker }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                    .simultaneousGesture(profileSwipe)
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets(top: 0, leading: 4, bottom: 0, trailing: 4))
                }
                if !app.waitingMail.isEmpty {
                    Section { NavigationLink { OutboxView() } label: { OutboxLabel() } }
                }
                if leeg { emptyState.listRowBackground(Color.clear) } else { cards(cleanups) }
            }
            .listStyle(.insetGrouped)
            .listSectionSpacing(.compact)
            .contentMargins(.top, 0, for: .scrollContent)
            .refreshable { await app.becameActive() }
            #else
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    titleView
                    if leeg { emptyState } else { cards(cleanups) }
                }
                .padding()
            }
            #endif
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button { app.compose() } label: { Label("Nieuw bericht", systemImage: "square.and.pencil") }
                    .help("Nieuw bericht (⌘N)")
            }
        }
        #if os(macOS)
        // Backspace = archiveren, losse Delete-toets (⌦) = verwijderen, net als in de inbox.
        // Op vensterniveau: het bericht rechts (webweergave) neemt de focus over.
        .onAppear {
            keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
                handleDeleteKey(event) ? nil : event
            }
        }
        .onDisappear {
            if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
            keyMonitor = nil
        }
        #endif
    }

    #if os(macOS)
    /// True als Backspace (51) of ⌦ (117) het gekozen bericht archiveerde of weggooide.
    private func handleDeleteKey(_ event: NSEvent) -> Bool {
        guard event.keyCode == 51 || event.keyCode == 117,
              event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty,
              let window = event.window, window.isKeyWindow,
              !(window.firstResponder is NSText), !(window.firstResponder is NSTextField),
              case .message(let account, let id)? = focus,
              let m = app.todayMessage(account: account, id: id) else { return false }
        let s = app.store(account)
        if event.keyCode == 51, AgentCategory.isPhishing(flags: m.flags) {
            // Verdacht: nooit naar Archief, Backspace zet hem in Ongewenst.
            guard let junk = s.mailbox(.junk)?.path else { return false }
            Task { await s.apply(.move(junk), to: [m]) }
        } else if event.keyCode == 51 {
            guard s.mailbox(.archive) != nil else { return false }
            Task { await s.apply(.archive, to: [m]) }
        } else {
            Task { await s.apply(.trash, to: [m]) }
        }
        focus = nil
        return true
    }
    #endif

    // MARK: - Secties

    private var titleView: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(Fmt.dayHeader(Date()))
                .font(.largeTitle.bold())
            Text(Date().formatted(.dateTime.weekday(.wide).day().month(.wide)).firstUppercased)
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
    }

    #if os(iOS)
    private var agendaHeader: some View {
        Text("Agenda").font(.headline).foregroundStyle(Color.primary).textCase(nil)
    }

    private var profilePicker: some View {
        @Bindable var app = app
        return Picker("Profiel", selection: $app.profile.animation(.snappy)) {
            ForEach(Profile.allCases) { Text($0.title).tag($0) }
        }
        .pickerStyle(.segmented)
    }

    /// Opzij vegen over de kop wisselt tussen Zakelijk en Privé. Niet over de berichten:
    /// daar betekent vegen archiveren of snoozen.
    private var profileSwipe: some Gesture {
        DragGesture(minimumDistance: 25).onEnded { v in
            guard sizeClass == .compact, abs(v.translation.width) > 50,
                  abs(v.translation.width) > abs(v.translation.height) * 1.5 else { return }
            withAnimation(.snappy) { app.profile = v.translation.width < 0 ? .prive : .zakelijk }
        }
    }
    #endif

    @ViewBuilder
    private func cards(_ cleanups: [TodayCleanup]) -> some View {
        messageCard("Verdacht", icon: "exclamationmark.shield",
                    hint: "Lijkt op phishing: klik niet op links en vul niets in. Naar Ongewenst zet hem weg; op de server gebeurt verder niets.",
                    messages: verdacht, section: .phishing, warning: true)
        agendaSection
        messageCard(AgentCategory.actie.title, icon: "checkmark.circle",
                    hint: "Iemand wacht op je. Beantwoord, of zet op Klaar als het al geregeld is.",
                    messages: actieNodig, section: .actie, category: .actie)
        messageCard(AgentCategory.afspraak.title, icon: "calendar",
                    hint: "Uitnodigingen en bevestigingen die je nog niet zag. Open er een om te antwoorden.",
                    messages: afspraken, section: .afspraak, category: .afspraak)
        messageCard("Terug uit snooze", icon: "alarm",
                    hint: "Berichten die je eerder wegzette en nu weer aandacht vragen.",
                    messages: terugUitSnooze, section: .snooze)
        messageCard("Belangrijk", icon: "star",
                    hint: "Ongelezen en de moeite waard. Lees, archiveer of snooze.",
                    messages: belangrijk, section: .belangrijk)
        messageCard("Opvolgen", icon: "flag",
                    hint: "Berichten met een vlag. Klaar haalt de vlag weg.",
                    messages: opvolgen, section: .opvolgen)
        waitingSection
        messageCard("Koude acquisitie", icon: "megaphone",
                    hint: "Ongevraagd verkoopaanbod van iemand die je nooit mailde. Er is niets verplaatst: Naar Ongewenst zet hem weg.",
                    messages: koud, section: .koud)
        opruimenSection(cleanups)
    }

    /// Eén groep: op de Mac een kaart, op iPhone en iPad een lijstsectie (nodig om te vegen).
    @ViewBuilder
    private func card<Content: View>(_ title: String, icon: String, hint: String, warning: Bool = false,
                                     @ViewBuilder content: () -> Content) -> some View {
        #if os(iOS)
        Section {
            content()
        } header: {
            sectionHeader(title, icon: icon, hint: hint, warning: warning).textCase(nil)
        }
        #else
        VStack(alignment: .leading, spacing: 4) {
            sectionHeader(title, icon: icon, hint: hint, warning: warning)
            content()
        }
        .padding(14)
        .glassEffect(warning ? .regular.tint(.red.opacity(0.18)) : .regular, in: RoundedRectangle(cornerRadius: 18))
        #endif
    }

    @ViewBuilder
    private var agendaSection: some View {
        if nextMeeting != nil || !agenda.isEmpty {
            #if os(iOS)
            if let next = nextMeeting {
                Section {
                    NextMeetingCard(occurrence: next, color: Color(hex: app.calendar.calendar(next.calendarID)?.colorHex) ?? .accentColor)
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(Color.clear)
                } header: { agendaHeader }
            }
            if !agenda.isEmpty {
                Section {
                    ForEach(agenda) { agendaRow($0) }
                } header: { if nextMeeting == nil { agendaHeader } }
            }
            #else
            VStack(alignment: .leading, spacing: 10) {
                Text("Agenda")
                    .font(.headline)
                if let next = nextMeeting {
                    NextMeetingCard(
                        occurrence: next,
                        color: Color(hex: app.calendar.calendar(next.calendarID)?.colorHex) ?? .accentColor
                    )
                }
                if !agenda.isEmpty {
                    VStack(alignment: .leading, spacing: 12) {
                        ForEach(agenda) { occurrence in
                            agendaRow(occurrence)
                        }
                    }
                    .padding(14)
                    .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 18))
                }
            }
            #endif
        }
    }

    private func sectionHeader(_ title: String, icon: String, hint: String, warning: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Label(title, systemImage: icon)
                .font(.headline)
                .foregroundStyle(warning ? Color.red : Color.primary)
                .help(hint)
            // Alleen bij phishing staat de uitleg erbij; de rest verschijnt als je de kop aanwijst.
            if warning {
                Text(hint)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.bottom, 2)
    }

    @ViewBuilder
    private func messageCard(_ title: String, icon: String, hint: String, messages: [TodayItem],
                             section: Kind, category: AgentCategory? = nil, warning: Bool = false) -> some View {
        if !messages.isEmpty {
            card(title, icon: icon, hint: hint, warning: warning) {
                ForEach(messages) { m in
                    messageRow(m, section: section, category: warning ? nil : category)
                }
            }
        }
    }

    /// Verzonden mail waarop na een paar werkdagen nog geen antwoord kwam (agent-label $MT_wacht).
    @ViewBuilder
    private var waitingSection: some View {
        let items = app.profileAccounts.flatMap { acc in app.store(acc.id).waitingItems.map { (acc.id, $0) } }
        if !items.isEmpty {
            card("Wacht op antwoord", icon: "hourglass",
                 hint: "Je stelde een vraag en kreeg na 5 werkdagen nog geen antwoord. Stuur een herinnering, of Klaar als het geregeld is.") {
                ForEach(items, id: \.1.id) { account, m in
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text("Aan " + (m.to.first?.displayName ?? "(onbekend)"))
                                .font(.subheadline.weight(.medium)).lineLimit(1)
                            Text(m.subject).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer(minLength: 8)
                        Text(Fmt.listDate(m.date)).font(.caption).foregroundStyle(.secondary)
                        Button("Herinnering") { remind(m, account: account) }
                            .buttonStyle(.borderless).font(.caption)
                        Button("Klaar") { Task { await app.store(account).dismissWaiting(m) } }
                            .buttonStyle(.borderless).font(.caption)
                    }
                    .padding(.vertical, 4)
                }
            }
        }
    }

    /// Opent een nieuw bericht als antwoord op je eigen mail, aan dezelfde ontvangers.
    private func remind(_ m: MessageSummary, account: String) {
        let subject = m.subject.lowercased().hasPrefix("re:") ? m.subject : "Re: " + m.subject
        app.composing = ComposeContext(to: m.to, cc: m.cc, subject: subject, body: app.signature(for: account),
                                       inReplyTo: m.messageID, references: m.messageID.map { [$0] } ?? [],
                                       accountID: account)
    }

    @ViewBuilder
    private func opruimenSection(_ lijst: [TodayCleanup]) -> some View {
        if !lijst.isEmpty {
            card("Opruimen", icon: "tray.and.arrow.down",
                 hint: "Groepen die je in één keer kunt wegzetten. Bekijk eerst wat erin zit; je kiest zelf welke meegaan.") {
                ForEach(lijst) { c in
                    let selected = focus == .cleanup(c.id)
                    Button {
                        focus = .cleanup(c.id)
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: c.icon)
                                .foregroundStyle(.secondary)
                                .frame(width: 22)
                            VStack(alignment: .leading, spacing: 1) {
                                Text("\(c.title) (\(c.items.count))")
                                    .font(.subheadline.weight(.medium))
                                Text("→ \(c.target)")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 8)
                            Text("Bekijk")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(Color.accentColor)
                            Image(systemName: "chevron.right")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 6)
                        .padding(.horizontal, 6)
                        .background(selected ? Color.accentColor.opacity(0.18) : .clear, in: RoundedRectangle(cornerRadius: 8))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    // MARK: - Rijen

    private func agendaRow(_ occurrence: EventOccurrence) -> some View {
        let link = occurrence.event.meetingLink
        return HStack(alignment: .top, spacing: 12) {
            Text(Fmt.timeRange(occurrence))
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .monospacedDigit()
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    Text(occurrence.event.summary)
                        .font(.subheadline.weight(.medium))
                        .lineLimit(2)
                    if link != nil {
                        Image(systemName: "video")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
                if let location = occurrence.event.location, !location.isEmpty {
                    Text(location)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 0)
            if let link {
                // Vanaf 10 minuten voor de start tot het einde: compact deelnemen.
                TimelineView(.periodic(from: .now, by: 30)) { context in
                    if context.date >= occurrence.start.addingTimeInterval(-10 * 60), context.date <= occurrence.end {
                        Button {
                            openURL(link.url)
                        } label: {
                            Label("Deelnemen", systemImage: "video.fill")
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    }
                }
            }
        }
        .opacity(occurrence.end < Date() ? 0.45 : 1)
    }

    private func messageRow(_ item: TodayItem, section: Kind, category: AgentCategory?) -> some View {
        let m = item.message
        let s = app.store(item.account)
        let selected = focus == .message(account: item.account, id: m.id)
        #if os(macOS)
        let showActions = hovered == item.id || selected
        #else
        // Vegen en lang drukken in plaats van knoppen, zodat de datum in beeld blijft.
        let showActions = false
        #endif
        return HStack(spacing: 8) {
            Button {
                app.activeAccountID = item.account
                focus = .message(account: item.account, id: m.id)
            } label: {
                HStack(spacing: 10) {
                    Avatar(address: m.from.first, size: 30)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(m.from.first?.displayName ?? "(onbekend)")
                                .font(.subheadline.weight(m.isSeen ? .regular : .semibold))
                                .lineLimit(1)
                            if let cat = item.category, cat != category {
                                Text(cat.title)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            if app.profileAccounts.count > 1 {
                                Text(app.accounts.first { $0.id == item.account }?.title ?? "")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        }
                        Text(m.subject.isEmpty ? "(geen onderwerp)" : m.subject)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 8)
                    if !showActions {
                        Text(Fmt.listDate(m.date))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if showActions {
                rowActions(item, store: s, section: section)
            }
        }
        .padding(.vertical, 5)
        .padding(.horizontal, 6)
        .background(selected ? Color.accentColor.opacity(0.18) : .clear, in: RoundedRectangle(cornerRadius: 8))
        #if os(macOS)
        .onHover { inside in
            if inside { hovered = item.id } else if hovered == item.id { hovered = nil }
        }
        #endif
        .contextMenu { contextActions(item, store: s) }
        #if os(iOS)
        .swipeActions(edge: .leading, allowsFullSwipe: true) { leadingSwipe(item, store: s, section: section) }
        .swipeActions(edge: .trailing, allowsFullSwipe: true) { trailingSwipe(item, store: s, section: section) }
        .snoozeDialog($snoozing, store: s, items: [item.message])
        #endif
    }

    #if os(iOS)
    @ViewBuilder
    private func leadingSwipe(_ item: TodayItem, store s: MailStore, section: Kind) -> some View {
        let m = item.message
        if section == .actie {
            Button("Beantwoord", systemImage: "arrowshape.turn.up.left") {
                app.activeAccountID = item.account
                Task { if let p = await s.open(m) { app.reply(to: m, parsed: p, all: false) } }
            }
            .tint(.blue)
        } else if section != .phishing, !m.isSeen {
            Button("Gelezen", systemImage: "envelope.open") { Task { await s.apply(.markRead(true), to: [m]) } }
                .tint(.blue)
        }
    }

    @ViewBuilder
    private func trailingSwipe(_ item: TodayItem, store s: MailStore, section: Kind) -> some View {
        let m = item.message
        switch section {
        case .phishing, .koud:
            if let junk = s.mailbox(.junk)?.path {
                Button("Ongewenst", systemImage: "xmark.bin") { Task { await s.apply(.move(junk), to: [m]) } }
                    .tint(.red)
            }
        case .afspraak:
            Button("Gezien", systemImage: "checkmark") { Task { await s.apply(.markRead(true), to: [m]) } }
                .tint(.green)
        case .opvolgen:
            Button("Klaar", systemImage: "flag.slash") { Task { await s.apply(.flag(false), to: [m]) } }
                .tint(.green)
        case .actie, .snooze, .belangrijk:
            if s.mailbox(.archive) != nil {
                Button(section == .actie ? "Klaar" : "Archiveer", systemImage: section == .actie ? "checkmark" : "archivebox") {
                    Task { await s.apply(.archive, to: [m]) }
                }
                .tint(.green)
            }
        }
        if section != .phishing, section != .koud {
            Button("Snooze", systemImage: "clock") { snoozing = SnoozeRequest(store: s, items: [m]) }
                .tint(.indigo)
        }
    }
    #endif

    /// Knoppen met tekst, per sectie wat je er meestal mee doet. Op de Mac verschijnen ze
    /// als je over de regel beweegt of hem kiest.
    @ViewBuilder
    private func rowActions(_ item: TodayItem, store s: MailStore, section: Kind) -> some View {
        let m = item.message
        let canArchive = s.mailbox(.archive) != nil
        HStack(spacing: 4) {
            switch section {
            case .phishing, .koud:
                // Enige knop: naar Ongewenst. Geen snooze, geen archief.
                if let junk = s.mailbox(.junk)?.path {
                    actionButton("Naar Ongewenst", icon: "xmark.bin", help: "Verplaats naar Ongewenst") {
                        Task { await s.apply(.move(junk), to: [m]) }
                    }
                }
            case .actie:
                actionButton("Beantwoord", icon: "arrowshape.turn.up.left") {
                    app.activeAccountID = item.account
                    Task { if let p = await s.open(m) { app.reply(to: m, parsed: p, all: false) } }
                }
                if canArchive {
                    actionButton("Klaar", icon: "checkmark", help: "Geregeld: naar Archief") {
                        Task { await s.apply(.archive, to: [m]) }
                    }
                }
            case .afspraak:
                actionButton("Gezien", icon: "checkmark", help: "Markeer als gelezen") {
                    Task { await s.apply(.markRead(true), to: [m]) }
                }
            case .opvolgen:
                actionButton("Klaar", icon: "flag.slash", help: "Vlag weghalen") {
                    Task { await s.apply(.flag(false), to: [m]) }
                }
            case .snooze, .belangrijk:
                if !m.isSeen {
                    actionButton("Gelezen", icon: "envelope.open", help: "Markeer als gelezen") {
                        Task { await s.apply(.markRead(true), to: [m]) }
                    }
                }
                if canArchive {
                    actionButton("Archiveer", icon: "archivebox", help: "Naar Archief") {
                        Task { await s.apply(.archive, to: [m]) }
                    }
                }
            }
            if section != .phishing, section != .koud {
                Menu {
                    snoozeOptions(m, store: s)
                } label: {
                    Image(systemName: "clock")
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("Snooze: later terug in de inbox")
                .accessibilityLabel("Snooze")
            }
        }
    }

    private func actionButton(_ title: String, icon: String, help: String? = nil, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            #if os(macOS)
            Label(title, systemImage: icon)
            #else
            Label(title, systemImage: icon).labelStyle(.iconOnly)
            #endif
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .help(help ?? title)
        .accessibilityLabel(title)
    }

    /// Snooze-keuzes voor één bericht, met de store van het account van het bericht.
    @ViewBuilder
    private func snoozeOptions(_ m: MessageSummary, store s: MailStore) -> some View {
        let options = MailStore.snoozeOptions()
        ForEach(options.indices, id: \.self) { i in
            let option = options[i]
            Button {
                Task { await s.snooze([m], until: option.date) }
            } label: {
                Text(option.label)
                Text(option.date.formatted(.dateTime.weekday(.abbreviated).hour().minute()))
            }
        }
    }

    /// Rechtsklik / lang drukken: zoals `MessageActionsMenu`, maar met de store van het
    /// account van het bericht en zonder Verwijderen (dat hoort niet op Vandaag).
    @ViewBuilder
    private func contextActions(_ item: TodayItem, store s: MailStore) -> some View {
        let m = item.message
        if item.isPhishing {
            if let junk = s.mailbox(.junk)?.path {
                Button("Naar Ongewenst", systemImage: "xmark.bin") {
                    Task { await s.apply(.move(junk), to: [m]) }
                }
            }
        } else {
            regularContextActions(item, store: s)
        }
    }

    @ViewBuilder
    private func regularContextActions(_ item: TodayItem, store s: MailStore) -> some View {
        let m = item.message
        if app.isColdSales(item) { CategoryMenu(store: s, message: m) }
        Menu("Snooze", systemImage: "clock") { snoozeOptions(m, store: s) }
        if let address = m.from.first?.address.lowercased(),
           let i = app.accounts.firstIndex(where: { $0.id == item.account }) {
            Button("Nooit belangrijk", systemImage: "star.slash") {
                app.accounts[i].categoryOverrides[address] = .other
            }
            Button("Altijd belangrijk", systemImage: "star") {
                app.accounts[i].categoryOverrides[address] = .important
            }
        }
        Button(m.isSeen ? "Markeer als ongelezen" : "Markeer als gelezen", systemImage: m.isSeen ? "envelope.badge" : "envelope.open") {
            Task { await s.apply(.markRead(!m.isSeen), to: [m]) }
        }
        Button(m.isFlagged ? "Haal vlag weg" : "Markeer met vlag", systemImage: "flag") {
            Task { await s.apply(.flag(!m.isFlagged), to: [m]) }
        }
        if s.mailbox(.archive) != nil {
            Button("Archiveer", systemImage: "archivebox") {
                Task { await s.apply(.archive, to: [m]) }
            }
        }
        Menu("Verplaats naar", systemImage: "folder") {
            ForEach(s.mailboxes.filter { $0.isSelectable && $0.path != m.mailbox }) { box in
                Button(box.title) {
                    Task { await s.apply(.move(box.path), to: [m]) }
                }
            }
        }
    }

    // MARK: - Lege staat

    private var emptyState: some View {
        VStack(spacing: 10) {
            Image(systemName: "sun.max")
                .font(.system(size: 52))
                .foregroundStyle(.secondary)
            Text("Niets dringends vandaag")
                .font(.title2.weight(.semibold))
            Text("Geniet ervan.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 60)
    }
}
