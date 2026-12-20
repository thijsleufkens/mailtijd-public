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
            CommandMenu("Postvak") {
                Button("Ververs") { Task { await app.mail.refreshAll(); await app.calendar.load(force: true) } }
                    .keyboardShortcut("r", modifiers: [.command, .shift])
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
