import SwiftUI
import MailtijdKit
#if os(macOS)
import AppKit
#endif

/// Eén regel in de lijst.
struct MessageRow: View {
    let message: MessageSummary
    var showsRecipient = false

    var person: EmailAddress? { showsRecipient ? message.to.first : message.from.first }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            ZStack(alignment: .topLeading) {
                Avatar(address: person, size: 40)
                if !message.isSeen {
                    Circle()
                        .fill(Color.accentColor)
                        .frame(width: 11, height: 11)
                        .overlay(Circle().stroke(.background, lineWidth: 2))
                        .offset(x: -3, y: -3)
                        .accessibilityElement()
                        .accessibilityLabel("Ongelezen")
                }
            }
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline) {
                    Text(showsRecipient ? "Aan: \(person?.displayName ?? "(nog niemand)")" : (person?.displayName ?? "(onbekend)"))
                        .font(.body.weight(message.isSeen ? .regular : .semibold))
                        .lineLimit(1)
                    Spacer(minLength: 6)
                    if message.hasAttachments {
                        Image(systemName: "paperclip")
                            .accessibilityLabel("Bijlage")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    if message.isFlagged {
                        Image(systemName: "flag.fill")
                            .accessibilityLabel("Gemarkeerd")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                    Text(Fmt.listDate(message.date))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                HStack(spacing: 4) {
                    if message.isAnswered {
                        Image(systemName: "arrowshape.turn.up.left.fill")
                            .accessibilityLabel("Beantwoord")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Text(message.subject.isEmpty ? "(geen onderwerp)" : message.subject)
                        .font(.subheadline.weight(message.isSeen ? .regular : .medium))
                        .lineLimit(1)
                }
                if let p = message.preview.map(PreviewText.clean), !p.isEmpty {
                    Text(p)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }
}

/// Eén gesprek in de lijst: het nieuwste bericht, plus aantal berichten en deelnemers.
struct ThreadRow: View {
    let thread: MessageThread
    let mailboxPath: String
    var showsRecipient = false

    var latest: MessageSummary { thread.latest }
    /// Alleen de berichten in deze map; acties gelden daarvoor.
    var messagesInBox: [MessageSummary] { thread.messages.filter { $0.mailbox == mailboxPath } }
    var isUnread: Bool { messagesInBox.contains { !$0.isSeen } }

    /// In Verzonden en Concepten: aan wie, in plaats van steeds jezelf.
    var recipientNames: String {
        guard let first = latest.to.first else { return "Aan: (nog niemand)" }
        return "Aan: \(first.displayName)" + (latest.to.count > 1 ? " +\(latest.to.count - 1)" : "")
    }

    ///Voornamen van deelnemers, komma-gescheiden, max 3.
    var participantNames: String {
        let names = thread.participants.prefix(3).map { address in
            address.displayName.split(separator: " ").first.map(String.init) ?? address.displayName
        }
        return names.joined(separator: ", ")
    }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            ZStack(alignment: .topLeading) {
                Avatar(address: showsRecipient ? latest.to.first : latest.from.first, size: 40)
                if isUnread {
                    Circle()
                        .fill(Color.accentColor)
                        .frame(width: 11, height: 11)
                        .overlay(Circle().stroke(.background, lineWidth: 2))
                        .offset(x: -3, y: -3)
                        .accessibilityElement()
                        .accessibilityLabel("Ongelezen")
                }
            }
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline) {
                    Text(showsRecipient ? recipientNames : participantNames)
                        .font(.body.weight(isUnread ? .semibold : .regular))
                        .lineLimit(1)
                    if messagesInBox.count > 1 {
                        Text("\(messagesInBox.count)")
                            .font(.caption2)
                            .padding(.horizontal, 6)
                            .background(.quaternary, in: Capsule())
                    }
                    Spacer(minLength: 6)
                    if latest.hasAttachments {
                        Image(systemName: "paperclip")
                            .accessibilityLabel("Bijlage")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    if thread.isFlagged {
                        Image(systemName: "flag.fill")
                            .accessibilityLabel("Gemarkeerd")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                    Text(Fmt.listDate(latest.date))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                HStack(spacing: 4) {
                    if latest.isAnswered {
                        Image(systemName: "arrowshape.turn.up.left.fill")
                            .accessibilityLabel("Beantwoord")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Text(latest.subject.isEmpty ? "(geen onderwerp)" : latest.subject)
                        .font(.subheadline.weight(isUnread ? .medium : .regular))
                        .lineLimit(1)
                }
                if let p = latest.preview.map(PreviewText.clean), !p.isEmpty {
                    Text(p)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }
}

/// De berichtenlijst van één map, met secties per dag en veegacties.
struct MailboxView: View {
    @Environment(AppModel.self) private var app
    let mailboxPath: String
    /// Gekozen regels; meer dan één geeft de actiebalk onderaan.
    @Binding var selection: Set<MessageSummary.ID>
    /// iPhone en iPad: een tik op een regel opent het bericht.
    var onOpen: (MessageSummary.ID) -> Void = { _ in }
    @State private var snoozing: SnoozeRequest?
    #if os(iOS)
    @State private var editMode: EditMode = .inactive
    #endif
    /// Toetsenbordfocus op de lijst, zodat sneltoetsen werken na een klik op een bericht.
    @FocusState private var listFocused: Bool
    @State private var searchText = ""
    @State private var searchResults: [MessageSummary]?
    @State private var filter: Filter = .all

    enum Filter: String, CaseIterable, Identifiable {
        case all = "Alles", unread = "Ongelezen", flagged = "Gemarkeerd"
        var id: String { rawValue }
    }

    var mail: MailStore { app.mail }
    var mailbox: Mailbox? { mail.mailboxes.first { $0.path == mailboxPath } }
    var isSentLike: Bool { mailbox?.role == .sent || mailbox?.role == .drafts }
    /// Gesprekken tonen als de instelling aan staat en er niet gezocht wordt.
    var showConversations: Bool { app.account.conversations && searchResults == nil }

    var visibleThreads: [MessageThread] {
        guard showConversations else { return [] }
        let base = mail.threads(in: mailboxPath, category: nil)
        switch filter {
        case .all: return base
        case .unread: return base.filter { $0.unreadCount > 0 }
        case .flagged: return base.filter(\.isFlagged)
        }
    }

    var groupedThreads: [(day: Date, items: [MessageThread])] {
        let cal = Calendar.current
        let groups = Dictionary(grouping: visibleThreads) { cal.startOfDay(for: $0.latest.date) }
        return groups.keys.sorted(by: >).map { ($0, groups[$0]!.sorted { $0.latest.date > $1.latest.date }) }
    }

    /// Alle berichten van een gesprek die in deze map staan.
    func messagesInMailbox(_ thread: MessageThread) -> [MessageSummary] {
        thread.messages.filter { $0.mailbox == mailboxPath }
    }

    var visible: [MessageSummary] {
        let base = searchResults ?? mail.list(mailboxPath)
        switch filter {
        case .all: return base
        case .unread: return base.filter { !$0.isSeen }
        case .flagged: return base.filter(\.isFlagged)
        }
    }

    var grouped: [(day: Date, items: [MessageSummary])] {
        let cal = Calendar.current
        let groups = Dictionary(grouping: visible) { cal.startOfDay(for: $0.date) }
        return groups.keys.sorted(by: >).map { ($0, groups[$0]!.sorted { $0.date > $1.date }) }
    }

    var body: some View {
        List(selection: $selection) {
            if mailbox?.role == .inbox, searchResults == nil, let next = app.calendar.nextUp() {
                NextMeetingCard(occurrence: next, color: Color(hex: app.calendar.calendar(next.calendarID)?.colorHex) ?? .accentColor)
                    .listRowSeparator(.hidden)
                    .listRowInsets(EdgeInsets(top: 4, leading: 12, bottom: 8, trailing: 12))
                    .listRowBackground(Color.clear)
            }
            if showConversations {
                ForEach(groupedThreads, id: \.day) { group in
                    Section(Fmt.dayHeader(group.day)) {
                        ForEach(group.items) { thread in
                            let items = messagesInMailbox(thread)
                            ThreadRow(thread: thread, mailboxPath: mailboxPath, showsRecipient: isSentLike)
                                .tag(thread.latest.id)
                                .swipeActions(edge: .leading, allowsFullSwipe: true) { leadingSwipe(items) }
                                .swipeActions(edge: .trailing, allowsFullSwipe: true) { trailingSwipe(items) }
                                .snoozeDialog($snoozing, store: mail, items: items)
                        }
                    }
                }
            } else {
                ForEach(grouped, id: \.day) { group in
                    Section(Fmt.dayHeader(group.day)) {
                        ForEach(group.items) { m in
                            MessageRow(message: m, showsRecipient: isSentLike)
                                .tag(m.id)
                                .swipeActions(edge: .leading, allowsFullSwipe: true) { leadingSwipe([m]) }
                                .swipeActions(edge: .trailing, allowsFullSwipe: true) { trailingSwipe([m]) }
                                .snoozeDialog($snoozing, store: mail, items: [m])
                        }
                    }
                }
            }
            if searchResults == nil && !(showConversations ? visibleThreads.isEmpty : visible.isEmpty) {
                loadMoreRow
            }
        }
        .listStyle(.plain)
        #if os(iOS)
        .contextMenu(forSelectionType: MessageSummary.ID.self) { rowMenu($0) } primaryAction: { ids in
            if let id = ids.first { onOpen(id) }
        }
        .environment(\.editMode, $editMode)
        .toolbar(editMode.isEditing ? .hidden : .automatic, for: .tabBar)
        #else
        .contextMenu(forSelectionType: MessageSummary.ID.self) { rowMenu($0) }
        #endif
        .safeAreaInset(edge: .bottom) {
            let items = chosen(selection)
            if showsBulkBar, !items.isEmpty {
                BulkBar(title: bulkTitle, items: items, onDone: finishSelecting)
            }
        }
        .onChange(of: mailboxPath) { _, _ in
            searchText = ""
            searchResults = nil
        }
        .overlay {
            let isEmpty = showConversations ? visibleThreads.isEmpty : visible.isEmpty
            if isEmpty && !mail.isRefreshing {
                if searchResults != nil {
                    ContentUnavailableView.search(text: searchText)
                } else if filter != .all {
                    ContentUnavailableView("Niets \(filter.rawValue.lowercased())", systemImage: "line.3.horizontal.decrease.circle", description: Text("Er zijn geen berichten die aan dit filter voldoen."))
                } else if mailbox?.role == .inbox {
                    ContentUnavailableView("Inbox leeg", systemImage: "checkmark.circle", description: Text("Alles is afgehandeld. Tijd voor koffie."))
                } else {
                    ContentUnavailableView("Geen berichten", systemImage: "tray", description: Text("\(mailbox?.title ?? "Deze map") is leeg."))
                }
            }
        }
        .navigationTitle(mailbox?.title ?? "Mail")
        .searchable(text: $searchText, prompt: "Zoek in \(mailbox?.title ?? "map")")
        .onSubmit(of: .search) {
            Task { searchResults = await mail.search(searchText, in: mailboxPath) }
        }
        .onChange(of: searchText) { _, new in
            if new.isEmpty { searchResults = nil }
        }
        .refreshable {
            try? await mail.refresh(mailboxPath)
            await app.calendar.load(force: true)
        }
        .task(id: mailboxPath) {
            mail.preload(mailboxPath)
            if mail.messages[mailboxPath] == nil || mailboxPath != mail.inbox?.path {
                try? await mail.refresh(mailboxPath)
            }
        }
        #if os(macOS)
        .focused($listFocused)
        .onChange(of: selection) { _, new in if !new.isEmpty { listFocused = true } }
        .onKeyPress { press in handleKeyPress(press) }
        .onDeleteCommand { handleDeleteCommand() }
        #endif
        .toolbar {
            #if os(iOS)
            ToolbarItem(placement: .primaryAction) {
                Button(editMode.isEditing ? "Gereed" : "Kies") {
                    withAnimation {
                        selection = []
                        editMode = editMode.isEditing ? .inactive : .active
                    }
                }
            }
            #endif
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    Picker("Filter", selection: $filter) {
                        ForEach(Filter.allCases) { Text($0.rawValue).tag($0) }
                    }
                } label: {
                    Label("Filter", systemImage: filter == .all ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill")
                }
            }
            ToolbarItem(placement: .primaryAction) {
                Button {
                    app.compose()
                } label: {
                    Label("Nieuw bericht", systemImage: "square.and.pencil")
                }
                .keyboardShortcut("n", modifiers: .command)
            }
        }
    }

    // MARK: - Meerdere tegelijk

    /// De berichten bij de gekozen regels; van een gesprek alles wat in deze map staat.
    private func chosen(_ ids: Set<MessageSummary.ID>) -> [MessageSummary] {
        guard !ids.isEmpty else { return [] }
        if showConversations {
            return visibleThreads.filter { ids.contains($0.latest.id) }.flatMap(messagesInMailbox)
        }
        return visible.filter { ids.contains($0.id) }
    }

    private var showsBulkBar: Bool {
        #if os(iOS)
        return editMode.isEditing
        #else
        return selection.count > 1
        #endif
    }

    private var bulkTitle: String {
        let n = selection.count
        if showConversations { return n == 1 ? "1 gesprek" : "\(n) gesprekken" }
        return n == 1 ? "1 bericht" : "\(n) berichten"
    }

    private func finishSelecting() {
        selection = []
        #if os(iOS)
        withAnimation { editMode = .inactive }
        #endif
    }

    @ViewBuilder
    private func rowMenu(_ ids: Set<MessageSummary.ID>) -> some View {
        let items = chosen(ids)
        if !items.isEmpty {
            MessageActionsMenu(items: items, isSingleRow: ids.count == 1, onDone: { if ids.count > 1 { finishSelecting() } })
        }
    }

    @ViewBuilder
    private func leadingSwipe(_ items: [MessageSummary]) -> some View {
        let anyUnread = items.contains { !$0.isSeen }
        Button {
            Task { await mail.apply(.markRead(anyUnread), to: items) }
        } label: {
            Label(anyUnread ? "Gelezen" : "Ongelezen", systemImage: anyUnread ? "envelope.open" : "envelope.badge")
        }
        .tint(.blue)
    }

    @ViewBuilder
    private func trailingSwipe(_ items: [MessageSummary]) -> some View {
        let flagged = items.contains(where: \.isFlagged)
        if mail.mailbox(.archive) != nil && mailbox?.role != .archive {
            Button {
                Task { await mail.apply(.archive, to: items) }
            } label: {
                Label("Archiveer", systemImage: "archivebox")
            }
            .tint(.green)
        }
        Button(role: .destructive) {
            Task { await mail.apply(.trash, to: items) }
        } label: {
            Label("Verwijder", systemImage: "trash")
        }
        Button {
            Task { await mail.apply(.flag(!flagged), to: items) }
        } label: {
            Label(flagged ? "Haal vlag weg" : "Markeer", systemImage: "flag")
        }
        .tint(.orange)
        #if os(iOS)
        Button {
            snoozing = SnoozeRequest(store: mail, items: items)
        } label: {
            Label("Snooze", systemImage: "clock")
        }
        .tint(.indigo)
        #endif
    }

    /// Onderaan de lijst: laadt vanzelf verder zodra hij in beeld komt.
    @ViewBuilder
    private var loadMoreRow: some View {
        let loaded = mail.list(mailboxPath).count
        let total = mail.serverCount[mailboxPath]
        HStack(spacing: 8) {
            Spacer()
            if mail.hasOlder(mailboxPath) {
                if mail.loadingOlder.contains(mailboxPath) {
                    ProgressView().controlSize(.small)
                }
                Text(total.map { "\(loaded.formatted()) van \($0.formatted()) geladen" } ?? "Oudere berichten laden…")
            } else {
                Text(loaded == 1 ? "1 bericht" : "Alle \(loaded.formatted()) berichten geladen")
            }
            Spacer()
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .listRowSeparator(.hidden)
        .onAppear {
            if mail.hasOlder(mailboxPath) { Task { await mail.loadOlder(mailboxPath) } }
        }
        .onTapGesture {
            if mail.hasOlder(mailboxPath) { Task { await mail.loadOlder(mailboxPath) } }
        }
    }

    #if os(macOS)
    // MARK: - Gmail-sneltoetsen

    /// True als er een tekstveld focus heeft; dan wordt er getypt en gelden de sneltoetsen niet.
    private var textFieldHasFocus: Bool {
        guard let responder = NSApp.keyWindow?.firstResponder else { return false }
        return responder is NSTextView || responder is NSTextField
    }

    private func handleKeyPress(_ press: KeyPress) -> KeyPress.Result {
        // Bestaande shortcuts met Cmd/Ctrl/Option (o.a. Cmd-K voor het palet) met rust laten.
        guard press.modifiers.intersection([.command, .control, .option]).isEmpty else { return .ignored }
        guard !textFieldHasFocus else { return .ignored }
        // Backspace = archiveren (zoals E), losse Delete-toets (⌦) = verwijderen (zoals #).
        let key: String = press.key == .delete ? "e" : press.key == .deleteForward ? "#" : press.characters.lowercased()
        return handleKey(key)
    }

    /// De lijst (NSTableView) vangt Backspace en ⌦ zelf af als "verwijder"-commando; die
    /// komen dus hier binnen en niet bij onKeyPress. Toetscode 117 is de losse Delete-toets.
    private func handleDeleteCommand() {
        guard !textFieldHasFocus else { return }
        _ = handleKey(NSApp.currentEvent?.keyCode == 117 ? "#" : "e")
    }

    private func handleKey(_ key: String) -> KeyPress.Result {
        let rows = showConversations ? groupedThreads.flatMap(\.items).map(\.latest) : grouped.flatMap(\.items)
        switch key {
        case "j": moveSelection(1, in: rows); return .handled
        case "k": moveSelection(-1, in: rows); return .handled
        case "c": app.compose(); return .handled
        case "/": focusSearchField(); return .handled
        default: break
        }

        // Acties gelden voor alles wat gekozen is; beantwoorden kan maar met één bericht.
        let items = chosen(selection)
        guard !items.isEmpty else { return .ignored }
        let single = selection.count == 1 ? rows.first { selection.contains($0.id) } : nil
        switch key {
        case "e":
            guard mail.mailbox(.archive) != nil, mailbox?.role != .archive else { return .ignored }
            Task { await mail.apply(.archive, to: items) }
        case "#":
            Task { await mail.apply(.trash, to: items) }
        case "r", "a":
            guard let single else { return .ignored }
            Task { if let p = await mail.open(single) { app.reply(to: single, parsed: p, all: key == "a") } }
            return .handled
        case "f":
            guard let single else { return .ignored }
            Task { if let p = await mail.open(single) { app.forward(p) } }
            return .handled
        case "s":
            Task { await mail.apply(.flag(!items.contains(where: \.isFlagged)), to: items) }
            return .handled
        case "u":
            Task { await mail.apply(.markRead(false), to: items) }
            return .handled
        case "h":
            guard let first = MailStore.snoozeOptions().first else { return .ignored }
            Task { await mail.snooze(items, until: first.date) }
        default:
            return .ignored
        }
        if selection.count > 1 { selection = [] }
        return .handled
    }

    private func moveSelection(_ delta: Int, in items: [MessageSummary]) {
        guard !items.isEmpty else { return }
        let chosen = items.indices.filter { selection.contains(items[$0].id) }
        guard let current = delta > 0 ? chosen.last : chosen.first else {
            selection = [items[0].id]
            return
        }
        selection = [items[min(max(current + delta, 0), items.count - 1)].id]
    }

    /// SwiftUI heeft geen publieke API om het zoekveld te focussen; zoek het
    /// NSSearchField in het venster en maak het first responder.
    private func focusSearchField() {
        guard let window = NSApp.keyWindow,
              let root = window.contentView?.superview ?? window.contentView,
              let field = root.firstSearchField() else { return }
        window.makeFirstResponder(field)
    }
    #endif
}

#if os(macOS)
private extension NSView {
    /// Het eerste zoekveld in de view-hiërarchie (om het zoekveld te kunnen focussen).
    func firstSearchField() -> NSSearchField? {
        if let field = self as? NSSearchField { return field }
        for subview in subviews {
            if let field = subview.firstSearchField() { return field }
        }
        return nil
    }
}
#endif

/// Acties in een contextmenu (rechtsklik op de Mac, lang drukken op iPhone), voor één regel
/// of voor alles wat gekozen is.
struct MessageActionsMenu: View {
    @Environment(AppModel.self) private var app
    let items: [MessageSummary]
    var isSingleRow = true
    var onDone: () -> Void = {}

    private func run(_ action: MailAction) {
        let mail = app.mail
        Task { await mail.apply(action, to: items) }
        onDone()
    }

    var body: some View {
        let mail = app.mail
        let anyUnread = items.contains { !$0.isSeen }
        let anyFlagged = items.contains(where: \.isFlagged)
        SnoozeMenu(items: items, onDone: onDone)
        if isSingleRow, let message = items.max(by: { $0.date < $1.date }),
           mail.inbox?.path == message.mailbox, let address = message.from.first?.address {
            Button("Nooit belangrijk", systemImage: "star.slash") {
                app.account.categoryOverrides[address.lowercased()] = .other
            }
            Button("Altijd belangrijk", systemImage: "star") {
                app.account.categoryOverrides[address.lowercased()] = .important
            }
        }
        Button(anyUnread ? "Markeer als gelezen" : "Markeer als ongelezen", systemImage: anyUnread ? "envelope.open" : "envelope.badge") {
            run(.markRead(anyUnread))
        }
        Button(anyFlagged ? "Haal vlag weg" : "Markeer met vlag", systemImage: "flag") { run(.flag(!anyFlagged)) }
        if let archive = mail.mailbox(.archive), archive.path != items.first?.mailbox {
            Button("Archiveer", systemImage: "archivebox") { run(.archive) }
        }
        Menu("Verplaats naar", systemImage: "folder") {
            ForEach(mail.mailboxes.filter { $0.isSelectable && $0.path != items.first?.mailbox }) { box in
                Button(box.title) { run(.move(box.path)) }
            }
        }
        Divider()
        Button("Verwijder", systemImage: "trash", role: .destructive) { run(.trash) }
    }
}

/// Onder de lijst zodra je meer dan één regel kiest (iPhone: na "Kies").
struct BulkBar: View {
    @Environment(AppModel.self) private var app
    let title: String
    let items: [MessageSummary]
    let onDone: () -> Void

    private var canArchive: Bool {
        guard let archive = app.mail.mailbox(.archive) else { return false }
        return archive.path != items.first?.mailbox
    }

    private func run(_ action: MailAction) {
        let mail = app.mail
        Task { await mail.apply(action, to: items) }
        onDone()
    }

    var body: some View {
        HStack(spacing: 14) {
            Text(title)
                .font(.callout.weight(.medium))
                .lineLimit(1)
            Spacer(minLength: 4)
            if canArchive {
                Button { run(.archive) } label: { Label("Archiveer", systemImage: "archivebox") }
                    .help("Archiveer")
            }
            Button { run(.trash) } label: { Label("Verwijder", systemImage: "trash") }
                .help("Verwijder")
            Menu {
                MessageActionsMenu(items: items, isSingleRow: false, onDone: onDone)
            } label: {
                Label("Meer", systemImage: "ellipsis.circle")
            }
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Snooze, markeer of verplaats")
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.borderless)
        .menuStyle(.borderlessButton)
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .glassEffect(.regular, in: Capsule())
        .padding(.horizontal, 12)
        .padding(.bottom, 8)
        #if os(macOS)
        // Het menu Bericht (⌘E, ⌘⌫, ⌘U…) werkt zo ook op alles wat gekozen is.
        .focusedSceneValue(\.messageActions, MessageActions(
            isRead: !items.contains { !$0.isSeen }, isFlagged: items.contains(where: \.isFlagged), canArchive: canArchive,
            toggleRead: { run(.markRead(items.contains { !$0.isSeen })) },
            toggleFlag: { run(.flag(!items.contains(where: \.isFlagged))) },
            archive: { run(.archive) }, trash: { run(.trash) }))
        #endif
    }
}
