import SwiftUI
import MailtijdKit

/// Administratie: alle mail met $MT_admin die nog niet geboekt is ($MT_geboekt ontbreekt),
/// uit de inbox én het archief van alle accounts van dit profiel, per kwartaal gegroepeerd.
/// Met "Geboekt" zet je $MT_geboekt op een bericht; de lijst werkt hij af tot hij leeg is.
struct AdminView: View {
    @Environment(AppModel.self) private var app
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var sizeClass
    #endif
    /// Gekozen factuur; de detailkolom (SplitRoot) of de navigatie (iPhone) toont hem.
    @Binding var selection: AdminItem.ID?
    /// Of de eerste lading klaar is (om de lege staat niet te vroeg te tonen).
    @State private var didLoad = false
    /// Facturen die na bevestiging naar de boekhouding gaan (meerdere berichten).
    @State private var pendingForward: [AdminItem]?

    /// Alle openstaande facturen van de accounts in dit profiel, nieuwste eerst.
    var items: [AdminItem] {
        app.profileAccounts.flatMap { app.store($0.id).adminItems }
            .sorted { $0.message.date > $1.message.date }
    }

    var loading: Bool {
        app.profileAccounts.contains { app.store($0.id).adminLoading }
    }

    /// Per kwartaal (nieuwste eerst) de facturen, op datum gesorteerd.
    var quarters: [(start: Date, label: String, items: [AdminItem])] {
        let cal = Calendar.current
        let groups = Dictionary(grouping: items) { item -> Date in
            let c = cal.dateComponents([.year, .month], from: item.message.date)
            let firstMonth = ((c.month ?? 1) - 1) / 3 * 3 + 1
            return cal.date(from: DateComponents(year: c.year, month: firstMonth)) ?? item.message.date
        }
        return groups.keys.sorted(by: >).map { start in
            let c = cal.dateComponents([.year, .month], from: start)
            let q = ((c.month ?? 1) - 1) / 3 + 1
            return (start, "Q\(q) \(c.year ?? 0)", groups[start]!.sorted { $0.message.date > $1.message.date })
        }
    }

    var body: some View {
        #if os(iOS)
        if sizeClass == .compact {
            // iPhone: het bericht opent bovenop deze lijst.
            list.navigationDestination(item: $selection) { id in
                if let item = items.first(where: { $0.id == id }) {
                    MessageView(summary: item.message)
                        .onAppear { app.activeAccountID = item.account }
                }
            }
        } else {
            list
        }
        #else
        list
        #endif
    }

    private var list: some View {
        List(selection: $selection) {
            ForEach(quarters, id: \.start) { quarter in
                Section {
                    ForEach(quarter.items) { item in
                        row(item)
                            .tag(item.id)
                    }
                } header: {
                    HStack {
                        Text(quarter.label)
                        Spacer()
                        if quarter.items.allSatisfy({ !bookkeepingAddress(for: $0).isEmpty }) {
                            Button("Alles naar boekhouding") {
                                if quarter.items.count > 1 {
                                    pendingForward = quarter.items
                                } else {
                                    Task { await forward(quarter.items) }
                                }
                            }
                            .buttonStyle(.borderless)
                            .font(.caption)
                        }
                        Button("Kwartaal geboekt") {
                            Task { await book(quarter.items) }
                        }
                        .buttonStyle(.borderless)
                        .font(.caption)
                    }
                }
            }
        }
        .listStyle(.plain)
        .overlay {
            if items.isEmpty {
                if didLoad && !loading {
                    ContentUnavailableView("Alles geboekt", systemImage: "checkmark.seal",
                                           description: Text("Geen facturen die nog in je boekhouding moeten."))
                } else {
                    ProgressView()
                }
            }
        }
        .navigationTitle("Administratie")
        .task {
            await load()
            didLoad = true
        }
        .refreshable { await load() }
        .confirmationDialog("Facturen doorsturen",
                            isPresented: Binding(get: { pendingForward != nil }, set: { if !$0 { pendingForward = nil } }),
                            titleVisibility: .visible) {
            Button("Doorstuur") {
                if let pendingForward {
                    Task { await forward(pendingForward) }
                }
            }
            Button("Annuleer", role: .cancel) {}
        } message: {
            if let pendingForward {
                Text(confirmMessage(for: pendingForward))
            }
        }
        .onChange(of: selection) { _, id in
            // Het bericht opent in de store van zijn eigen account.
            if let item = items.first(where: { $0.id == id }) {
                app.activeAccountID = item.account
            }
        }
    }

    /// Laadt de administratie van elk account van dit profiel.
    private func load() async {
        for account in app.profileAccounts {
            await app.store(account.id).loadAdmin()
        }
    }

    /// Boekt een groep facturen, per account zodat elke store zijn eigen lijst bijwerkt.
    private func book(_ items: [AdminItem]) async {
        for (account, group) in Dictionary(grouping: items, by: \.account) {
            await app.store(account).setBooked(group, booked: true)
        }
    }

    /// Het boekhoudadres van het account van een factuur; leeg = knop tonen heeft geen zin.
    private func bookkeepingAddress(for item: AdminItem) -> String {
        app.store(item.account).account().bookkeepingAddress.trimmingCharacters(in: .whitespaces)
    }

    /// Sturt een groep facturen door naar de boekhouding, per account.
    private func forward(_ items: [AdminItem]) async {
        for (account, group) in Dictionary(grouping: items, by: \.account) {
            await app.store(account).sendToBookkeeping(group)
        }
    }

    /// Bevestigingstekst bij meerdere facturen: "12 facturen doorsturen naar <adres>?".
    private func confirmMessage(for items: [AdminItem]) -> String {
        let addresses = Set(items.map { bookkeepingAddress(for: $0) }).sorted().joined(separator: ", ")
        let n = items.count
        return n == 1 ? "1 factuur doorsturen naar \(addresses)?" : "\(n) facturen doorsturen naar \(addresses)?"
    }

    private func row(_ item: AdminItem) -> some View {
        let m = item.message
        let store = app.store(item.account)
        let boxName: String = {
            guard let box = store.mailboxes.first(where: { $0.path == item.mailbox }) else { return item.mailbox }
            switch box.role {
            case .inbox: return "Inbox"
            case .archive: return "Archief"
            default: return box.displayName
            }
        }()
        return HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(m.from.first?.displayName ?? "(onbekend)")
                    .font(.body.weight(.semibold))
                    .lineLimit(1)
                Text(m.subject.isEmpty ? "(geen onderwerp)" : m.subject)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                HStack(spacing: 6) {
                    Text(Fmt.listDate(m.date))
                    Text(boxName)
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            if m.hasAttachments {
                Image(systemName: "paperclip")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Button {
                Task { await store.setBooked([item], booked: true) }
            } label: {
                Label("Geboekt", systemImage: "checkmark.circle")
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            if !bookkeepingAddress(for: item).isEmpty {
                if store.bookkeepingBusy.contains(item.message.id) {
                    ProgressView()
                        .controlSize(.small)
                } else {
                    Button {
                        Task { await store.sendToBookkeeping([item]) }
                    } label: {
                        Label("Naar boekhouding", systemImage: "tray.and.arrow.up")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }
        }
        .padding(.vertical, 4)
        .contextMenu {
            Button("Geboekt", systemImage: "checkmark.circle") {
                Task { await store.setBooked([item], booked: true) }
            }
            CategoryMenu(store: store, message: m)
        }
    }
}
