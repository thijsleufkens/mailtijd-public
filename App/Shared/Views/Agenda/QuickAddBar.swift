import SwiftUI
import MailtijdKit

/// Snelinvoer zoals Fantastical: "morgen 14:00 overleg met Jan in Utrecht" + Enter.
/// Toont live hoe de tekst begrepen wordt, zodat je nooit verrast wordt.
struct QuickAddBar: View {
    @Environment(AppModel.self) private var app
    @State private var text = ""
    @State private var busy = false
    @State private var error: String?
    @FocusState private var focused: Bool

    private var parsed: QuickAddResult? {
        QuickAdd.parse(text, now: Date(), calendar: .current)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Image(systemName: "sparkles")
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                TextField("Nieuwe afspraak, bijv. ‘vrijdag 10-11 review in Utrecht’", text: $text)
                    .textFieldStyle(.plain)
                    .focused($focused)
                    .onSubmit(add)
                    .disabled(busy)
                if busy {
                    ProgressView().controlSize(.small)
                } else if parsed != nil {
                    Button(action: add) {
                        Image(systemName: "arrow.up.circle.fill").font(.title3)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(Color.accentColor)
                    .accessibilityLabel("Afspraak toevoegen")
                }
            }
            if let p = parsed, !text.isEmpty {
                Text(preview(p))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .transition(.opacity)
            } else if let error {
                Text(error).font(.caption).foregroundStyle(.red)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 18))
        .animation(.snappy, value: parsed)
    }

    private func preview(_ p: QuickAddResult) -> String {
        var parts = [p.title]
        if p.isAllDay {
            parts.append(p.start.formatted(.dateTime.weekday(.wide).day().month(.wide)) + ", hele dag")
        } else {
            parts.append(p.start.formatted(.dateTime.weekday(.wide).day().month(.wide).hour().minute())
                         + "–" + p.end.formatted(.dateTime.hour().minute()))
        }
        if let loc = p.location { parts.append(loc) }
        return parts.joined(separator: " · ")
    }

    private func add() {
        guard let p = parsed, !busy else { return }
        guard let calendarID = app.calendar.defaultCalendarID else {
            error = "Geen agenda om in te schrijven."
            return
        }
        busy = true
        error = nil
        Task {
            do {
                try await app.calendar.create(
                    EventDraft(summary: p.title, location: p.location, start: p.start, end: p.end, isAllDay: p.isAllDay),
                    in: calendarID)
                text = ""
            } catch {
                self.error = CalendarStore.describe(error)
            }
            busy = false
        }
    }
}
