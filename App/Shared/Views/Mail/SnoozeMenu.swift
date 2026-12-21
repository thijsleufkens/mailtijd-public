import SwiftUI
import MailtijdKit

/// Menu om berichten weg te leggen tot een later moment (snooze), zoals in Gmail.
struct SnoozeMenu: View {
    @Environment(AppModel.self) private var app
    let items: [MessageSummary]
    var onDone: () -> Void = {}

    private var options: [(label: String, date: Date)] { MailStore.snoozeOptions() }

    var body: some View {
        Menu {
            ForEach(options.indices, id: \.self) { i in
                let option = options[i]
                Button {
                    Task { await app.mail.snooze(items, until: option.date) }
                    onDone()
                } label: {
                    Text(option.label)
                    Text(option.date.formatted(.dateTime.weekday(.abbreviated).hour().minute()))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        } label: {
            Label("Snooze", systemImage: "clock")
        }
    }
}

/// Berichten waarvoor je na het vegen nog een moment kiest.
struct SnoozeRequest {
    let store: MailStore
    let items: [MessageSummary]
}

extension View {
    /// Vraagt tot wanneer; vegen zelf kiest dus nooit een tijd voor je.
    /// Hangt aan de regel zelf, zodat het ballonnetje naar het goede bericht wijst.
    func snoozeDialog(_ request: Binding<SnoozeRequest?>, store: MailStore, items: [MessageSummary]) -> some View {
        confirmationDialog("Snooze tot", isPresented: Binding(get: {
            guard let r = request.wrappedValue else { return false }
            return r.store === store && r.items.map(\.id) == items.map(\.id)
        }, set: { if !$0 { request.wrappedValue = nil } }),
                           titleVisibility: .visible, presenting: request.wrappedValue) { r in
            ForEach(MailStore.snoozeOptions(), id: \.label) { option in
                Button("\(option.label) (\(option.date.formatted(.dateTime.weekday(.abbreviated).hour().minute())))") {
                    Task { await r.store.snooze(r.items, until: option.date) }
                }
            }
            Button("Annuleer", role: .cancel) {}
        }
    }
}
