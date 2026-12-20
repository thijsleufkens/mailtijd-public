import SwiftUI
import MailtijdKit

/// "Afmelden" voor een nieuwsbrief. Eén klik meldt af zonder browser als de afzender dat
/// ondersteunt; een afmeldmail vraagt eerst bevestiging; anders opent de afmeldpagina.
struct UnsubscribeButton: View {
    let store: MailStore
    let message: MessageSummary
    /// Compact: alleen een icoon met tekst bij hover (voor in lijsten).
    var compact = false
    var onUnsubscribed: () -> Void = {}

    @Environment(\.openURL) private var openURL
    @State private var state: Status = .idle
    @State private var confirmMail = false

    enum Status: Equatable { case idle, busy, done, failed(String) }

    var body: some View {
        if let u = message.unsubscribe {
            let alreadyDone = state == .done || store.isUnsubscribed(message)
            Group {
                if alreadyDone {
                    label("Afgemeld", icon: "checkmark.circle")
                        .foregroundStyle(.secondary)
                } else if state == .busy {
                    ProgressView().controlSize(.small)
                } else {
                    Button { start(u) } label: {
                        label(u.isAutomatic ? "Afmelden" : "Afmelden…", icon: "hand.raised")
                    }
                    .buttonStyle(.borderless)
                    .help(helpText(u))
                }
            }
            .confirmationDialog("Afmeldmail versturen?", isPresented: $confirmMail, titleVisibility: .visible) {
                Button("Verstuur afmeldmail") { Task { await run() } }
                Button("Annuleer", role: .cancel) {}
            } message: {
                Text(u.explanation)
            }
        }
    }

    private func helpText(_ u: Unsubscribe) -> String {
        if case .failed(let reason) = state { return reason }
        return u.explanation
    }

    @ViewBuilder private func label(_ text: String, icon: String) -> some View {
        if compact {
            Label(text, systemImage: icon).labelStyle(.iconOnly)
                .overlay(alignment: .topTrailing) {
                    if case .failed = state {
                        Circle().fill(.red).frame(width: 6, height: 6)
                    }
                }
        } else {
            HStack(spacing: 6) {
                Label(text, systemImage: icon).font(.subheadline)
                if case .failed(let reason) = state {
                    Text(reason).font(.caption).foregroundStyle(.red).lineLimit(2)
                }
            }
        }
    }

    private func start(_ u: Unsubscribe) {
        switch u {
        case .oneClick: Task { await run() }
        case .mailto: confirmMail = true
        case .web(let url): openURL(url)
        }
    }

    private func run() async {
        state = .busy
        do {
            try await store.unsubscribe(message)
            state = .done
            onUnsubscribed()
        } catch {
            state = .failed(error.localizedDescription)
        }
    }
}
