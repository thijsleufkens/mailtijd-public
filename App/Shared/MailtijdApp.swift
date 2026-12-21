import SwiftUI
import MailtijdKit
#if os(iOS)
import BackgroundTasks
#endif

@main
struct MailtijdApp: App {
    @State private var app = AppModel()
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(app)
                .task { await app.start() }
                .onChange(of: phase) { _, new in
                    switch new {
                    case .active:
                        app.mail.startWatching()
                        Task { await app.mail.refreshAll() }
                    case .background:
                        #if os(iOS)
                        app.mail.stopWatching()
                        BackgroundRefresh.schedule()
                        #endif
                    default:
                        break
                    }
                }
        }
        #if os(iOS)
        .backgroundTask(.appRefresh(BackgroundRefresh.identifier)) {
            await BackgroundRefresh.run()
        }
        #endif
        #if os(macOS)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Nieuw bericht") { app.compose() }
                    .keyboardShortcut("n", modifiers: .command)
            }
            CommandGroup(replacing: .undoRedo) {
                // In een tekstveld (opstellen, zoeken) blijft ⌘Z gewoon tekst terugdraaien;
                // daarbuiten draait hij de laatste mailactie terug (archiveren, verplaatsen…).
                Button(app.mailUndoLabel.map { "Herstel: \($0)" } ?? "Herstel") { app.undoOrTextUndo() }
                    .keyboardShortcut("z", modifiers: .command)
                Button("Opnieuw") { NSApp.sendAction(Selector(("redo:")), to: nil, from: nil) }
                    .keyboardShortcut("z", modifiers: [.command, .shift])
            }
            MessageFindCommands()
            MessageCommands()
            CommandMenu("Postvak") {
                // ⇧⌘N zoals in Apple Mail; ⇧⌘R is Allen beantwoorden.
                Button("Ververs") { Task { await app.mail.refreshAll(); await app.calendar.load(force: true) } }
                    .keyboardShortcut("n", modifiers: [.command, .shift])
                Button("Ga naar vandaag") { app.selection = .today }
                    .keyboardShortcut("0", modifiers: .command)
                Button("Ga naar inbox") { app.selection = app.inboxSelection }
                    .keyboardShortcut("1", modifiers: .command)
                Button("Ga naar agenda") { app.selection = .agenda }
                    .keyboardShortcut("2", modifiers: .command)
            }
        }
        #endif
        #if os(macOS)
        WindowGroup("Nieuw bericht", id: "compose", for: UUID.self) { $id in
            if let id, let ctx = app.composeWindows[id] {
                ComposeView(context: ctx)
                    .environment(app)
                    .onDisappear { app.composeWindows[id] = nil }
            }
        }
        .defaultSize(width: 860, height: 820)
        .restorationBehavior(.disabled)
        WindowGroup("Afspraak", id: "event", for: String.self) { $id in
            if let id, let o = app.eventWindows[id] {
                EventDetailView(occurrence: o, windowed: true)
                    .environment(app)
                    .onDisappear { app.eventWindows[id] = nil }
            }
        }
        .defaultSize(width: 760, height: 620)
        .restorationBehavior(.disabled)
        Settings {
            SettingsView()
                .environment(app)
        }
        #endif
    }
}

#if os(iOS)
/// Op de achtergrond nieuwe mail ophalen en melden. iOS bepaalt zelf wanneer (meestal
/// elke 15-60 minuten); er is geen pushserver, dus geen mail via derden.
enum BackgroundRefresh {
    static let identifier = "nl.datawijs.mailtijd.verversen"

    static func schedule() {
        let request = BGAppRefreshTaskRequest(identifier: identifier)
        request.earliestBeginDate = Date(timeIntervalSinceNow: 15 * 60)
        try? BGTaskScheduler.shared.submit(request)
    }

    static func run() async {
        schedule()
        let model = AppModel()
        guard !model.needsOnboarding else { return }
        await model.mail.refreshAll()
        if let inbox = model.mail.inbox?.path {
            await Notifier.newMail(in: model.mail.list(inbox), enabled: model.account.notifyNewMail)
        }
    }
}
#endif

#if os(macOS)
/// ⌘F zoekt in het geopende bericht; ⌘G en ⇧⌘G springen tussen de treffers.
struct MessageFindCommands: Commands {
    @FocusedValue(\.messageFind) private var find

    var body: some Commands {
        CommandGroup(after: .textEditing) {
            Button("Zoek in bericht…") { find?.show() }
                .keyboardShortcut("f", modifiers: .command)
                .disabled(find == nil)
            Button("Volgende treffer") { find?.next() }
                .keyboardShortcut("g", modifiers: .command)
                .disabled(find == nil)
            Button("Vorige treffer") { find?.previous() }
                .keyboardShortcut("g", modifiers: [.command, .shift])
                .disabled(find == nil)
        }
    }
}
#endif

#if os(macOS)
/// Wat het menu "Bericht" met het geopende bericht kan doen. MessageView zet dit als
/// focused value; zonder open bericht staan de menu-items uit.
struct MessageActions {
    var isRead: Bool
    var isFlagged: Bool
    var canArchive: Bool
    var reply: (() -> Void)?
    var replyAll: (() -> Void)?
    var forward: (() -> Void)?
    var print: (() -> Void)?
    var toggleRead: () -> Void
    var toggleFlag: () -> Void
    var archive: () -> Void
    var trash: () -> Void
}

struct MessageActionsKey: FocusedValueKey {
    typealias Value = MessageActions
}

extension FocusedValues {
    var messageActions: MessageActions? {
        get { self[MessageActionsKey.self] }
        set { self[MessageActionsKey.self] = newValue }
    }
}

/// Menu "Bericht" met de gangbare Mail-sneltoetsen.
struct MessageCommands: Commands {
    @FocusedValue(\.messageActions) private var actions

    var body: some Commands {
        CommandGroup(replacing: .printItem) {
            Button("Druk af…") { actions?.print?() }
                .keyboardShortcut("p", modifiers: .command)
                .disabled(actions?.print == nil)
        }
        CommandMenu("Bericht") {
            Button("Beantwoord") { actions?.reply?() }
                .keyboardShortcut("r", modifiers: .command)
                .disabled(actions?.reply == nil)
            Button("Allen beantwoorden") { actions?.replyAll?() }
                .keyboardShortcut("r", modifiers: [.command, .shift])
                .disabled(actions?.replyAll == nil)
            Button("Stuur door") { actions?.forward?() }
                .keyboardShortcut("f", modifiers: [.command, .shift])
                .disabled(actions?.forward == nil)
            Divider()
            Button(actions?.isRead == false ? "Markeer als gelezen" : "Markeer als ongelezen") { actions?.toggleRead() }
                .keyboardShortcut("u", modifiers: .command)
                .disabled(actions == nil)
            Button(actions?.isFlagged == true ? "Haal markering weg" : "Markeer") { actions?.toggleFlag() }
                .keyboardShortcut("l", modifiers: [.command, .shift])
                .disabled(actions == nil)
            Divider()
            Button("Archiveer") { actions?.archive() }
                .keyboardShortcut("e", modifiers: .command)
                .disabled(actions?.canArchive != true)
            Button("Verwijder") { actions?.trash() }
                .keyboardShortcut(.delete, modifiers: .command)
                .disabled(actions == nil)
        }
    }
}
#endif
