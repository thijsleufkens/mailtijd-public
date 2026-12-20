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
                        .accessibilityHidden(true)
                }
            }
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline) {
                    Text(showsRecipient ? "Aan: \(person?.displayName ?? "")" : (person?.displayName ?? "(onbekend)"))
                        .font(.body.weight(message.isSeen ? .regular : .semibold))
                        .lineLimit(1)
                    Spacer(minLength: 6)
                    if message.hasAttachments {
                        Image(systemName: "paperclip")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    if message.isFlagged {
                        Image(systemName: "flag.fill")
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
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Text(message.subject.isEmpty ? "(geen onderwerp)" : message.subject)
                        .font(.subheadline.weight(message.isSeen ? .regular : .medium))
                        .lineLimit(1)
                }
                if let p = message.preview, !p.isEmpty {
                    Text(p)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(message.isSeen ? [] : .isHeader)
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
                Avatar(address: latest.from.first, size: 40)
                if isUnread {
                    Circle()
                        .fill(Color.accentColor)
                        .frame(width: 11, height: 11)
                        .overlay(Circle().stroke(.background, lineWidth: 2))
                        .offset(x: -3, y: -3)
                        .accessibilityHidden(true)
                }
            }
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline) {
                    Text(participantNames)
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
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    if thread.isFlagged {
                        Image(systemName: "flag.fill")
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
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Text(latest.subject.isEmpty ? "(geen onderwerp)" : latest.subject)
                        .font(.subheadline.weight(isUnread ? .medium : .regular))
                        .lineLimit(1)
                }
                if let p = latest.preview, !p.isEmpty {
                    Text(p)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isUnread ? .isHeader : [])
    }
}

/// De berichtenlijst van één map, met secties per dag en veegacties.
struct MailboxView: View {
    @Environment(AppModel.self) private var app
    let mailboxPath: String
    @Binding var selection: MessageSummary.ID?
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
                            let latest = thread.latest
                            let anyUnread = items.contains { !$0.isSeen }
                            ThreadRow(thread: thread, mailboxPath: mailboxPath, showsRecipient: isSentLike)
                                .tag(latest.id)
                                .swipeActions(edge: .leading, allowsFullSwipe: true) {
                                    Button {
                                        Task { await mail.apply(.markRead(!anyUnread), to: items) }
                                    } label: {
                                        Label(anyUnread ? "Gelezen" : "Ongelezen", systemImage: anyUnread ? "envelope.open" : "envelope.badge")
                                    }
                                    .tint(.blue)
                                }
                                .swipeActions(edge: .trailing, allowsFullSwipe: true) {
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
                                        Task { await mail.apply(.flag(!thread.isFlagged), to: items) }
                                    } label: {
                                        Label(thread.isFlagged ? "Haal vlag weg" : "Markeer", systemImage: "flag")
                                    }
                                    .tint(.orange)
                                    #if os(iOS)
                                    if let first = MailStore.snoozeOptions().first {
                                        Button {
                                            Task { await mail.snooze(items, until: first.date) }
                                        } label: {
                                            Label("Snooze", systemImage: "clock")
                                        }
                                        .tint(.orange)
                                    }
                                    #endif
                                }
                                .contextMenu {
                                    MessageActionsMenu(message: latest)
                                }
                        }
                    }
                }
            } else {
                ForEach(grouped, id: \.day) { group in
                    Section(Fmt.dayHeader(group.day)) {
                        ForEach(group.items) { m in
                            MessageRow(message: m, showsRecipient: isSentLike)
                                .tag(m.id)
                                .swipeActions(edge: .leading, allowsFullSwipe: true) {
                                    Button {
                                        Task { await mail.apply(.markRead(!m.isSeen), to: [m]) }
                                    } label: {
                                        Label(m.isSeen ? "Ongelezen" : "Gelezen", systemImage: m.isSeen ? "envelope.badge" : "envelope.open")
                                    }
                                    .tint(.blue)
                                }
                                .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                                    if mail.mailbox(.archive) != nil && mailbox?.role != .archive {
                                        Button {
                                            Task { await mail.apply(.archive, to: [m]) }
                                        } label: {
                                            Label("Archiveer", systemImage: "archivebox")
                                        }
                                        .tint(.green)
                                    }
                                    Button(role: .destructive) {
                                        Task { await mail.apply(.trash, to: [m]) }
                                    } label: {
                                        Label("Verwijder", systemImage: "trash")
                                    }
                                    Button {
                                        Task { await mail.apply(.flag(!m.isFlagged), to: [m]) }
                                    } label: {
                                        Label(m.isFlagged ? "Haal vlag weg" : "Markeer", systemImage: "flag")
                                    }
                                    .tint(.orange)
                                    #if os(iOS)
                                    if let first = MailStore.snoozeOptions().first {
                                        Button {
                                            Task { await mail.snooze([m], until: first.date) }
                                        } label: {
                                            Label("Snooze", systemImage: "clock")
                                        }
                                        .tint(.orange)
                                    }
                                    #endif
                                }
                                .contextMenu { MessageActionsMenu(message: m) }
                        }
                    }
                }
            }
            if searchResults == nil && !(showConversations ? visibleThreads.isEmpty : visible.isEmpty) {
                loadMoreRow
            }
        }
        .listStyle(.plain)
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
                    ContentUnavailableView("Inbox leeg", systemImage: "tray", description: Text("Lekker rustig."))
                }
            }
        }
        .navigationTitle(mailbox?.displayName.replacingOccurrences(of: "INBOX", with: "Inbox") ?? "Mail")
        .searchable(text: $searchText, prompt: "Zoek in \(mailbox?.displayName ?? "map")")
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
        .onChange(of: selection) { _, new in if new != nil { listFocused = true } }
        .onKeyPress { press in handleKeyPress(press) }
        .onDeleteCommand { handleDeleteCommand() }
        #endif
        .toolbar {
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

        // In gespreksmodus werken sneltoetsen op alle berichten van het gesprek in deze map.
        let items: [MessageSummary]
        let actionItems: [MessageSummary]
        if showConversations {
            let threads = groupedThreads.flatMap { $0.items }
            items = threads.map { $0.latest }
            guard let id = selection,
                  let thread = threads.first(where: { $0.latest.id == id }) else {
                // Alleen navigatie-toetsen afhandelen als er geen selectie is.
                switch key {
                case "j": moveSelection(1, in: items); return .handled
                case "k": moveSelection(-1, in: items); return .handled
                case "c": app.compose(); return .handled
                case "/": focusSearchField(); return .handled
                default: return .ignored
                }
            }
            actionItems = messagesInMailbox(thread)
            let m = thread.latest
            switch key {
            case "j": moveSelection(1, in: items); return .handled
            case "k": moveSelection(-1, in: items); return .handled
            case "c": app.compose(); return .handled
            case "/": focusSearchField(); return .handled
            case "e":
                guard mail.mailbox(.archive) != nil, mailbox?.role != .archive else { return .ignored }
                Task { await mail.apply(.archive, to: actionItems) }
            case "#":
                Task { await mail.apply(.trash, to: actionItems) }
            case "r":
                Task { if let p = await mail.open(m) { app.reply(to: m, parsed: p, all: false) } }
            case "a":
                Task { if let p = await mail.open(m) { app.reply(to: m, parsed: p, all: true) } }
            case "f":
                Task { if let p = await mail.open(m) { app.forward(p) } }
            case "s":
                Task { await mail.apply(.flag(!thread.isFlagged), to: actionItems) }
            case "u":
                Task { await mail.apply(.markRead(false), to: actionItems) }
            case "h":
                guard let first = MailStore.snoozeOptions().first else { return .ignored }
                Task { await mail.snooze(actionItems, until: first.date) }
            default:
                return .ignored
            }
            return .handled
        } else {
            items = grouped.flatMap { $0.items }
            actionItems = []
        }

        switch key {
        case "j": moveSelection(1, in: items); return .handled
        case "k": moveSelection(-1, in: items); return .handled
        case "c": app.compose(); return .handled
        case "/": focusSearchField(); return .handled
        default: break
        }

        guard let id = selection, let m = items.first(where: { $0.id == id }) else { return .ignored }
        switch key {
        case "e":
            guard mail.mailbox(.archive) != nil, mailbox?.role != .archive else { return .ignored }
            Task { await mail.apply(.archive, to: [m]) }
        case "#":
            Task { await mail.apply(.trash, to: [m]) }
        case "r":
            Task { if let p = await mail.open(m) { app.reply(to: m, parsed: p, all: false) } }
        case "a":
            Task { if let p = await mail.open(m) { app.reply(to: m, parsed: p, all: true) } }
        case "f":
            Task { if let p = await mail.open(m) { app.forward(p) } }
        case "s":
            Task { await mail.apply(.flag(!m.isFlagged), to: [m]) }
        case "u":
            Task { await mail.apply(.markRead(false), to: [m]) }
        case "h":
            guard let first = MailStore.snoozeOptions().first else { return .ignored }
            Task { await mail.snooze([m], until: first.date) }
        default:
            return .ignored
        }
        return .handled
    }

    private func moveSelection(_ delta: Int, in items: [MessageSummary]) {
        guard !items.isEmpty else { return }
        guard let current = selection, let index = items.firstIndex(where: { $0.id == current }) else {
            selection = items.first?.id
            return
        }
        selection = items[min(max(index + delta, 0), items.count - 1)].id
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

/// Acties in een contextmenu (rechtsklik op de Mac, lang drukken op iPhone).
struct MessageActionsMenu: View {
    @Environment(AppModel.self) private var app
    let message: MessageSummary

    var body: some View {
        let mail = app.mail
        SnoozeMenu(items: [message])
        if mail.inbox?.path == message.mailbox, let address = message.from.first?.address {
            Button("Nooit belangrijk", systemImage: "star.slash") {
                app.account.categoryOverrides[address.lowercased()] = .other
            }
            Button("Altijd belangrijk", systemImage: "star") {
                app.account.categoryOverrides[address.lowercased()] = .important
            }
        }
        Button(message.isSeen ? "Markeer als ongelezen" : "Markeer als gelezen", systemImage: message.isSeen ? "envelope.badge" : "envelope.open") {
            Task { await mail.apply(.markRead(!message.isSeen), to: [message]) }
        }
        Button(message.isFlagged ? "Haal vlag weg" : "Markeer met vlag", systemImage: "flag") {
            Task { await mail.apply(.flag(!message.isFlagged), to: [message]) }
        }
        if mail.mailbox(.archive) != nil {
            Button("Archiveer", systemImage: "archivebox") {
                Task { await mail.apply(.archive, to: [message]) }
            }
        }
        Menu("Verplaats naar", systemImage: "folder") {
            ForEach(mail.mailboxes.filter { $0.isSelectable && $0.path != message.mailbox }) { box in
                Button(box.displayName) {
                    Task { await mail.apply(.move(box.path), to: [message]) }
                }
            }
        }
        Divider()
        Button("Verwijder", systemImage: "trash", role: .destructive) {
            Task { await mail.apply(.trash, to: [message]) }
        }
    }
}
