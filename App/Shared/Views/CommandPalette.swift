import SwiftUI
import MailtijdKit

/// Eén resultaat in het commandopalet.
struct PaletteItem: Identifiable {
    let id: String
    let title: String
    let subtitle: String?
    let icon: String
    let action: () -> Void

    init(id: String, title: String, subtitle: String? = nil, icon: String, action: @escaping () -> Void) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.icon = icon
        self.action = action
    }
}

/// Cmd-K-commandopalet, zoals in Notion/Linear: één zoekveld bovenaan, daaronder
/// resultaten in groepen. Pijltjes kiezen, Enter voert uit, Esc sluit.
struct CommandPalette: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss

    @State private var query = ""
    @State private var selectedID: PaletteItem.ID?
    @State private var didRun = false
    @FocusState private var fieldFocused: Bool

    private struct PaletteSection: Identifiable {
        let header: String
        let items: [PaletteItem]
        var id: String { header }
    }

    // MARK: - Resultaten

    private var sections: [PaletteSection] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        var out: [PaletteSection] = []

        let actions = [
            PaletteItem(id: "actie-nieuw", title: "Nieuw bericht", icon: "square.and.pencil") {
                app.compose()
            },
            PaletteItem(id: "actie-vandaag", title: "Ga naar Vandaag", icon: "sun.max") {
                app.selection = .today
            },
            PaletteItem(id: "actie-agenda", title: "Ga naar Agenda", icon: "calendar") {
                app.selection = .agenda
            },
            PaletteItem(id: "actie-uitgaand", title: "Ga naar Uitgaand", icon: "tray.and.arrow.up") {
                app.selection = .outbox
            },
            PaletteItem(id: "actie-ververs", title: "Alles verversen", icon: "arrow.clockwise") {
                Task { await app.mail.refreshAll() }
            },
        ].filter { q.isEmpty || $0.title.lowercased().contains(q) }
        out.append(PaletteSection(header: "Acties", items: actions))

        let folders = app.mail.mailboxes.filter(\.isSelectable).map { box in
            PaletteItem(
                id: "map-\(box.path)",
                title: box.title,
                subtitle: "Map",
                icon: Self.icon(for: box)
            ) {
                app.selection = .mailbox(box.path, account: app.activeAccountID)
            }
        }.filter { q.isEmpty || $0.title.lowercased().contains(q) }
        out.append(PaletteSection(header: "Mappen", items: folders))

        if q.count >= 2, let inbox = app.mail.inbox {
            let messages = app.mail.list(inbox.path).filter { m in
                m.subject.lowercased().contains(q)
                    || m.from.contains { $0.address.lowercased().contains(q) || ($0.name?.lowercased().contains(q) ?? false) }
            }.prefix(8).map { m in
                PaletteItem(
                    id: "bericht-\(m.id)",
                    title: m.subject.isEmpty ? "(geen onderwerp)" : m.subject,
                    subtitle: m.from.first?.displayName,
                    icon: "envelope"
                ) {
                    app.selection = .mailbox(inbox.path, account: app.activeAccountID)
                    app.openMessage = m.id
                }
            }
            out.append(PaletteSection(header: "Berichten", items: Array(messages)))
        }

        let now = Date()
        let appointments = app.calendar.occurrences.filter { o in
            o.end >= now && o.event.summary.lowercased().contains(q)
        }.prefix(5).map { o in
            PaletteItem(
                id: "afspraak-\(o.id)",
                title: o.event.summary,
                subtitle: "\(Fmt.dayHeader(o.start)) · \(Fmt.timeRange(o))",
                icon: "calendar"
            ) {
                app.selection = .agenda
            }
        }
        out.append(PaletteSection(header: "Afspraken", items: Array(appointments)))

        return out.filter { !$0.items.isEmpty }
    }

    private var allItems: [PaletteItem] { sections.flatMap(\.items) }

    /// Het gemarkeerde item; standaard het eerste resultaat.
    private var selectedItemID: PaletteItem.ID? {
        let items = allItems
        if let selectedID, items.contains(where: { $0.id == selectedID }) { return selectedID }
        return items.first?.id
    }

    private static func icon(for box: Mailbox) -> String {
        switch box.role {
        case .inbox: return "tray"
        case .sent: return "paperplane"
        case .drafts: return "doc"
        case .trash: return "trash"
        case .junk: return "xmark.bin"
        case .archive: return "archivebox"
        case .flagged: return "flag"
        default: return "folder"
        }
    }

    // MARK: - Bediening

    private func moveSelection(_ delta: Int) {
        let items = allItems
        guard !items.isEmpty else { return }
        let current = selectedItemID.flatMap { id in items.firstIndex { $0.id == id } } ?? 0
        let next = min(max(current + delta, 0), items.count - 1)
        selectedID = items[next].id
    }

    private func run(_ item: PaletteItem) {
        guard !didRun else { return }
        didRun = true
        dismiss()
        item.action()
    }

    private func runSelected() {
        guard let id = selectedItemID, let item = allItems.first(where: { $0.id == id }) else { return }
        run(item)
    }

    // MARK: - View

    var body: some View {
        VStack(spacing: 0) {
            TextField("Typ een opdracht of zoek in mail en agenda…", text: $query)
                .textFieldStyle(.plain)
                .font(.title3)
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .focused($fieldFocused)
                .onSubmit { runSelected() }
                .onKeyPress(.upArrow) { moveSelection(-1); return .handled }
                .onKeyPress(.downArrow) { moveSelection(1); return .handled }
                .onKeyPress(.escape) { dismiss(); return .handled }
            Divider()
            if allItems.isEmpty {
                ContentUnavailableView("Geen resultaten", systemImage: "magnifyingglass", description: Text("Probeer een andere zoekterm."))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 2) {
                            ForEach(sections) { section in
                                Text(section.header)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .padding(.horizontal, 16)
                                    .padding(.top, 10)
                                ForEach(section.items) { item in
                                    row(item)
                                }
                            }
                        }
                        .padding(.bottom, 8)
                    }
                    .onChange(of: selectedItemID) { _, id in
                        guard let id else { return }
                        proxy.scrollTo(id, anchor: .center)
                    }
                }
            }
            Divider()
            Text("Kies met de pijltjes · Enter voert uit · Esc sluit")
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
        }
        .onChange(of: query) { _, _ in selectedID = nil }
        .onAppear { fieldFocused = true }
        #if os(macOS)
        .frame(width: 560, height: 460)
        #else
        .frame(maxWidth: 560, maxHeight: 620)
        #endif
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 18))
        .padding()
        // Werken ook als het zoekveld geen focus heeft (bijvoorbeeld na een klik op een rij).
        .onKeyPress(.upArrow) { moveSelection(-1); return .handled }
        .onKeyPress(.downArrow) { moveSelection(1); return .handled }
        .onKeyPress(.return) { runSelected(); return .handled }
        .onKeyPress(.escape) { dismiss(); return .handled }
    }

    private func row(_ item: PaletteItem) -> some View {
        let isSelected = item.id == selectedItemID
        return Button {
            run(item)
        } label: {
            HStack(spacing: 10) {
                Image(systemName: item.icon)
                    .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
                    .frame(width: 22)
                VStack(alignment: .leading, spacing: 1) {
                    Text(item.title)
                        .lineLimit(1)
                    if let subtitle = item.subtitle, !subtitle.isEmpty {
                        Text(subtitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 6)
            .background(isSelected ? Color.accentColor.opacity(0.15) : Color.clear, in: RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .id(item.id)
    }
}
