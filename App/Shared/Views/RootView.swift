import SwiftUI
import MailtijdKit

struct RootView: View {
    @Environment(AppModel.self) private var app
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var sizeClass
    #endif
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        @Bindable var app = app
        Group {
            if app.needsOnboarding {
                OnboardingView()
            } else {
                #if os(iOS)
                if sizeClass == .compact {
                    PhoneRoot()
                } else {
                    SplitRoot()
                }
                #else
                SplitRoot()
                #endif
            }
        }
        .sheet(isPresented: $app.showPalette) {
            CommandPalette()
                .environment(app)
        }
        .background {
            // Verborgen knop die de Cmd-K-sneltoets registreert. Opacity 0 in plaats van
            // .hidden(), zodat de sneltoets zeker actief blijft.
            Button("") {
                app.showPalette = true
            }
            .keyboardShortcut("k", modifiers: .command)
            .opacity(0)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
        #if os(macOS)
        // Op de Mac een eigen venster, dat je zelf groot kunt maken.
        .onChange(of: app.composing?.id) { _, _ in
            guard let ctx = app.composing else { return }
            app.composeWindows[ctx.id] = ctx
            app.composing = nil
            openWindow(id: "compose", value: ctx.id)
        }
        #else
        .sheet(item: $app.composing) { ctx in
            ComposeView(context: ctx)
                .environment(app)
        }
        #endif
        .overlay(alignment: .bottom) {
            if let store = app.sendingStore, let pending = store.pendingSend {
                PendingSendBar(pending: pending) {
                    if let ctx = store.cancelPendingSend(pending.id) { app.composing = ctx }
                }
                .padding(.bottom, 70)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.snappy, value: app.sendingStore?.pendingSend?.id)
        .overlay(alignment: .bottom) {
            UndoBar(mail: app.mail)
                .padding(.bottom, 70)
                .animation(.snappy, value: app.mail.undo?.label)
        }
        .overlay(alignment: .top) {
            if let store = app.errorStore, let err = store.lastError {
                ErrorBanner(message: app.profileAccounts.count > 1 ? "\(store.account().title): \(err)" : err) { store.lastError = nil }
                    .padding(.top, 8)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
    }
}

#if os(iOS)
/// iPhone: tabbladen Mail, Agenda, Instellingen.
struct PhoneRoot: View {
    @Environment(AppModel.self) private var app
    @State private var tab = "vandaag"
    @State private var todayFocus: TodayFocus?

    var body: some View {
        TabView(selection: $tab) {
            Tab("Vandaag", systemImage: "sun.max", value: "vandaag") {
                NavigationStack {
                    TodayView(focus: $todayFocus)
                        .navigationDestination(item: $todayFocus) { focus in
                            TodayDetail(focus: focus, onDone: { todayFocus = nil })
                        }
                }
            }
            Tab("Mail", systemImage: "tray", value: "mail") {
                NavigationStack {
                    PhoneMailbox(path: app.mail.inbox?.path ?? "INBOX")
                        .toolbar {
                            ToolbarItem(placement: .topBarLeading) {
                                NavigationLink {
                                    MailboxPicker()
                                } label: {
                                    Label("Mappen", systemImage: "folder")
                                }
                            }
                        }
                }
            }
            .badge(app.mail.unread[app.mail.inbox?.path ?? "INBOX"] ?? 0)
            Tab("Agenda", systemImage: "calendar", value: "agenda") {
                NavigationStack { AgendaView() }
            }
            Tab("Instellingen", systemImage: "gearshape", value: "instellingen") {
                NavigationStack { SettingsView().navigationTitle("Instellingen") }
            }
        }
        .tabBarMinimizeBehavior(.onScrollDown)
        .onChange(of: app.openMessage) { _, id in
            guard let id else { return }
            tab = "vandaag"
            todayFocus = .message(account: app.activeAccountID, id: id)
            app.openMessage = nil
        }
        .onChange(of: app.selection) { _, sel in
            switch sel {
            case .today: tab = "vandaag"
            case .agenda: tab = "agenda"
            case .mailbox, .admin, nil: break
            }
        }
    }
}
#endif

/// Lijst + push naar het bericht (iPhone).
struct PhoneMailbox: View {
    let path: String
    @State private var selected: MessageSummary.ID?
    @Environment(AppModel.self) private var app

    var body: some View {
        MailboxView(mailboxPath: path, selection: $selected)
            .navigationDestination(item: $selected) { id in
                if let m = app.mail.list(path).first(where: { $0.id == id }) {
                    MessageView(summary: m)
                }
            }
    }
}

struct MailboxPicker: View {
    @Environment(AppModel.self) private var app
    @State private var adminSelection: AdminItem.ID?

    var body: some View {
        @Bindable var app = app
        List {
            NavigationLink {
                AdminView(selection: $adminSelection)
            } label: {
                Label("Administratie", systemImage: "doc.text")
            }
            Picker("Profiel", selection: $app.profile) {
                ForEach(Profile.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            .listRowBackground(Color.clear)
            ForEach(app.profileAccounts) { account in
                let store = app.store(account.id)
                Section(account.title) {
                    ForEach(store.mailboxes.filter(\.isSelectable)) { box in
                        NavigationLink {
                            PhoneMailbox(path: box.path)
                                .onAppear { app.activeAccountID = account.id }
                        } label: {
                            MailboxLabel(box: box, unread: store.unread[box.path] ?? 0)
                        }
                        .contextMenu { MailboxMenu(store: store, box: box) }
                    }
                }
            }
        }
        .navigationTitle("Mappen")
    }
}

struct MailboxLabel: View {
    let box: Mailbox
    let unread: Int

    var icon: String {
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

    var title: String {
        switch box.role {
        case .inbox: return "Inbox"
        case .sent: return "Verzonden"
        case .drafts: return "Concepten"
        case .trash: return "Prullenbak"
        case .junk: return "Ongewenst"
        case .archive: return "Archief"
        default: return box.displayName
        }
    }

    var body: some View {
        Label(title, systemImage: icon)
            .badge(unread)
            .padding(.leading, CGFloat(max(0, box.depth)) * 12)
    }
}

/// iPad en Mac: drie kolommen (mappen + agenda | lijst | bericht).
struct SplitRoot: View {
    @Environment(AppModel.self) private var app
    @State private var selectedMessage: MessageSummary.ID?
    @State private var selectedAdmin: AdminItem.ID?
    @State private var pendingOpen: MessageSummary.ID?
    @State private var todayFocus: TodayFocus?

    /// De gekozen factuur in het administratie-overzicht, uit welk account dan ook.
    private var selectedAdminItem: AdminItem? {
        guard let id = selectedAdmin else { return nil }
        return app.profileAccounts.flatMap { app.store($0.id).adminItems }.first { $0.id == id }
    }

    var body: some View {
        @Bindable var app = app
        NavigationSplitView {
            List(selection: $app.selection) {
                // Vandaag en Agenda bovenaan: altijd in beeld, hoe lang de mappenlijst ook is.
                Label("Vandaag", systemImage: "sun.max")
                    .tag(SidebarItem.today)
                Label("Agenda", systemImage: "calendar")
                    .tag(SidebarItem.agenda)
                let adminCount = app.profileAccounts.reduce(0) { $0 + app.store($1.id).adminItems.count }
                // .tag moet buitenom de badge: andersom raakt de zijbalk de tag kwijt en is
                // de rij niet meer te kiezen.
                Label("Administratie", systemImage: "doc.text")
                    .badge(adminCount)
                    .tag(SidebarItem.admin)
                if let next = app.calendar.nextUp() {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(next.event.summary).font(.subheadline.weight(.medium)).lineLimit(1)
                        Text(Fmt.relative(next.start)).font(.caption).foregroundStyle(.secondary)
                    }
                    .padding(.leading, 28)
                    .selectionDisabled()
                }
                ForEach(app.profileAccounts) { account in
                    let store = app.store(account.id)
                    Section(account.title) {
                        ForEach(store.mailboxes.filter(\.isSelectable)) { box in
                            MailboxLabel(box: box, unread: store.unread[box.path] ?? 0)
                                .tag(SidebarItem.mailbox(box.path, account: account.id))
                                .contextMenu { MailboxMenu(store: store, box: box) }
                        }
                    }
                }
                if app.profileAccounts.isEmpty {
                    Button("Voeg een \(app.profile.title.lowercased()) account toe", systemImage: "plus") {
                        app.showSettings = true
                    }
                    .buttonStyle(.borderless)
                }
            }
            .safeAreaInset(edge: .top) {
                Picker("Profiel", selection: $app.profile) {
                    ForEach(Profile.allCases) { p in Label(p.title, systemImage: p.icon).tag(p) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .padding(.horizontal, 12)
                .padding(.bottom, 6)
            }
            .navigationTitle("Mailtijd")
            .navigationSplitViewColumnWidth(min: 200, ideal: 230)
            .refreshable { await app.mail.refreshAll() }
        } content: {
            switch app.selection {
            case .today:
                TodayView(focus: $todayFocus)
                    .navigationSplitViewColumnWidth(min: 460, ideal: 600)
            case .agenda:
                AgendaSidebar()
                    .navigationSplitViewColumnWidth(min: 240, ideal: 270, max: 320)
            case .admin:
                AdminView(selection: $selectedAdmin)
                    .navigationSplitViewColumnWidth(min: 320, ideal: 380)
            case .mailbox(let path, _):
                MailboxView(mailboxPath: path, selection: $selectedMessage)
                    .navigationSplitViewColumnWidth(min: 320, ideal: 380)
            case nil:
                ContentUnavailableView("Kies een map", systemImage: "tray")
            }
        } detail: {
            if case .mailbox(let path, _) = app.selection,
               let id = selectedMessage,
               let m = app.mail.list(path).first(where: { $0.id == id }) {
                MessageView(summary: m)
                    .id(m.id)
            } else if app.selection == .today {
                if let todayFocus {
                    TodayDetail(focus: todayFocus, onDone: { self.todayFocus = nil })
                } else {
                    ContentUnavailableView("Vandaag", systemImage: "sun.max",
                                           description: Text("Kies links een bericht om het hier te lezen, of bekijk een groep onder Opruimen."))
                }
            } else if app.selection == .agenda {
                // De agenda zelf, breed; afspraakdetails in een sluitbaar paneel rechts.
                NavigationStack {
                    AgendaView()
                        .environment(\.eventDetailInline, true)
                }
            } else if app.selection == .admin {
                if let item = selectedAdminItem {
                    MessageView(summary: item.message)
                        .id(item.message.id)
                        .onAppear { app.activeAccountID = item.account }
                } else {
                    ContentUnavailableView("Kies een factuur", systemImage: "doc.text",
                                           description: Text("Klik links een factuur aan om hem hier te lezen."))
                }
            } else {
                ContentUnavailableView("Geen bericht gekozen", systemImage: "envelope.open")
            }
        }
        .onChange(of: app.selection) { _, _ in
            selectedMessage = pendingOpen
            pendingOpen = nil
            selectedAdmin = nil
        }
        .onChange(of: app.openMessage) { _, newValue in
            guard let id = newValue else { return }
            app.openMessage = nil
            selectedMessage = id
            // Als de map wisselt, neemt de selectie-onChange hierboven pendingOpen over.
            pendingOpen = id
        }
    }
}

/// "Versturen… Ongedaan maken", met aftellende balk.
struct PendingSendBar: View {
    let pending: PendingSend
    let cancel: () -> Void

    var body: some View {
        TimelineView(.animation) { ctx in
            let left = max(0, pending.sendAt.timeIntervalSince(ctx.date))
            HStack(spacing: 10) {
                Image(systemName: "paperplane.fill")
                    .foregroundStyle(Color.accentColor)
                Text("Versturen naar \(pending.context.to.first?.displayName ?? "…")")
                    .lineLimit(1)
                Text("\(Int(left.rounded(.up)))")
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                Button("Ongedaan maken", action: cancel)
                    .buttonStyle(.plain)
                    .fontWeight(.semibold)
                    .foregroundStyle(Color.accentColor)
            }
            .font(.callout)
            .padding(.horizontal, 14)
            .padding(.vertical, 7)
            .glassEffect(.regular, in: Capsule())
            .fixedSize()
        }
    }
}

/// Rechts bij Vandaag (of na doorklikken op iPhone): het gekozen bericht of een opruimgroep.
struct TodayDetail: View {
    @Environment(AppModel.self) private var app
    let focus: TodayFocus
    var onDone: () -> Void = {}

    var body: some View {
        switch focus {
        case .message(let account, let id):
            if let m = app.todayMessage(account: account, id: id) {
                MessageView(summary: m)
                    .id(m.id)
                    .onAppear { app.activeAccountID = account }
            } else {
                ContentUnavailableView("Bericht staat niet meer in de inbox", systemImage: "checkmark.circle")
            }
        case .cleanup(let id):
            TodayCleanupReview(cleanupID: id, onDone: onDone)
                .id(id)
        }
    }
}

/// Rechtsklikmenu (of lang indrukken) op een map in de zijbalk.
struct MailboxMenu: View {
    let store: MailStore
    let box: Mailbox

    var body: some View {
        Button("Alles als gelezen markeren", systemImage: "envelope.open") {
            Task { await store.markAllRead(box.path) }
        }
        .disabled((store.unread[box.path] ?? 0) == 0)
    }
}
