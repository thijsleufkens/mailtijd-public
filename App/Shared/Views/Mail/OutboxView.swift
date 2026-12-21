import SwiftUI
import MailtijdKit

/// Berichten die nog verstuurd moeten worden: ingepland, of blijven staan na een fout ("Uitgaand").
struct OutboxView: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        List(app.mail.outbox) { item in
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(item.subject.isEmpty ? "(geen onderwerp)" : item.subject)
                        .font(.subheadline.weight(.medium))
                        .lineLimit(1)
                    Text("Aan: \(item.to.joined(separator: ", "))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Text(item.sendAt.formatted(date: .abbreviated, time: .shortened))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if let problem = item.problem {
                        Label(problem, systemImage: "exclamationmark.triangle")
                            .font(.caption)
                            .foregroundStyle(.orange)
                            .fixedSize(horizontal: false, vertical: true)
                        Button("Verstuur nu") { app.mail.sendNow(item) }
                            .buttonStyle(.borderless)
                            .font(.caption)
                    }
                }
                Spacer(minLength: 8)
                Button(role: .destructive) {
                    app.mail.unschedule(item)
                } label: {
                    Image(systemName: "trash")
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Niet versturen")
            }
            .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                Button(role: .destructive) {
                    app.mail.unschedule(item)
                } label: {
                    Label("Niet versturen", systemImage: "trash")
                }
            }
        }
        .overlay {
            if app.mail.outbox.isEmpty {
                ContentUnavailableView("Niets ingepland", systemImage: "clock")
            }
        }
        .navigationTitle("Uitgaand")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
    }
}
