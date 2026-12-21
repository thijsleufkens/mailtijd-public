import SwiftUI
import MailtijdKit

/// Berichten die nog verstuurd moeten worden: ingepland, of blijven staan na een fout ("Uitgaand").
/// Van alle accounts van het profiel.
struct OutboxView: View {
    @Environment(AppModel.self) private var app
    /// Weghalen gooit de tekst echt weg, dus eerst vragen.
    @State private var removing: WaitingMail?

    var body: some View {
        let waiting = app.waitingMail
        List(waiting) { row($0) }
            .overlay {
                if waiting.isEmpty {
                    ContentUnavailableView("Niets ingepland", systemImage: "clock",
                                           description: Text("Ingeplande mail en mail die niet verstuurd kon worden, staat hier."))
                }
            }
            .navigationTitle("Uitgaand")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .confirmationDialog("Niet versturen?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
                                titleVisibility: .visible, presenting: removing) { w in
                Button("Verwijder bericht", role: .destructive) { app.store(w.account).unschedule(w.mail) }
                Button("Annuleer", role: .cancel) {}
            } message: { w in
                Text("'\(title(w.mail))' wordt niet verstuurd en is daarna weg.")
            }
    }

    private func title(_ mail: QueuedMail) -> String { mail.subject.isEmpty ? "(geen onderwerp)" : mail.subject }

    private func row(_ w: WaitingMail) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title(w.mail))
                .font(.subheadline.weight(.medium))
                .lineLimit(1)
            Text("Aan: \(w.mail.to.joined(separator: ", "))")
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            if app.profileAccounts.count > 1 {
                Text("Vanaf: \(app.store(w.account).account().title)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if let problem = w.mail.problem {
                Label(problem, systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Label(w.mail.sendAt.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated).hour().minute()), systemImage: "clock")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            HStack(spacing: 16) {
                Button("Verstuur nu") { app.store(w.account).sendNow(w.mail) }
                Button("Niet versturen", role: .destructive) { removing = w }
            }
            .buttonStyle(.borderless)
            .font(.caption)
            .padding(.top, 2)
        }
        .padding(.vertical, 4)
    }
}

/// Regel in de zijbalk, in Mappen en bovenaan Vandaag op iPhone. Oranje als er iets misging.
struct OutboxLabel: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        let waiting = app.waitingMail
        let failed = waiting.contains { $0.mail.problem != nil }
        Label {
            Text("Uitgaand")
        } icon: {
            Image(systemName: failed ? "exclamationmark.triangle" : "tray.and.arrow.up")
                .foregroundStyle(failed ? AnyShapeStyle(.orange) : AnyShapeStyle(.tint))
        }
        .badge(waiting.count)
        .accessibilityValue(failed ? "\(waiting.count), niet verstuurd" : "\(waiting.count)")
    }
}
