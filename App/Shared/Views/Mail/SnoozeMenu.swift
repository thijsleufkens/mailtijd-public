import SwiftUI
import MailtijdKit

/// Menu om berichten weg te leggen tot een later moment (snooze), zoals in Gmail.
struct SnoozeMenu: View {
    @Environment(AppModel.self) private var app
    let items: [MessageSummary]

    private var options: [(label: String, date: Date)] { MailStore.snoozeOptions() }

    var body: some View {
        Menu {
            ForEach(options.indices, id: \.self) { i in
                let option = options[i]
                Button {
                    Task { await app.mail.snooze(items, until: option.date) }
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
