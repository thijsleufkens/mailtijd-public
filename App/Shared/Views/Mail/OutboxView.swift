import SwiftUI
import MailtijdKit

/// Ingeplande berichten die nog verstuurd moeten worden ("Uitgaand").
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
