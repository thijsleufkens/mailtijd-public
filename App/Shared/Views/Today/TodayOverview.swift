import SwiftUI
import MailtijdKit

/// Rechts bij Vandaag (Mac en iPad) zolang er geen bericht open staat: de dag als tijdlijn,
/// met snelinvoer erboven en wat er daarna komt eronder.
struct TodayOverview: View {
    @Environment(AppModel.self) private var app

    /// De eerste afspraken vanaf morgen.
    private var later: [EventOccurrence] {
        let cal = Calendar.current
        let tomorrow = cal.date(byAdding: .day, value: 1, to: cal.startOfDay(for: Date()))!
        return Array(app.calendar.occurrences.filter { $0.start >= tomorrow }.prefix(4))
    }

    var body: some View {
        if app.calendarAccount.hasCalendar {
            VStack(spacing: 0) {
                QuickAddBar()
                    .padding(.horizontal)
                    .padding(.vertical, 10)
                DayTimelineView(day: Date())
                    .id(Calendar.current.startOfDay(for: Date()))
                if !later.isEmpty {
                    Divider()
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Hierna").font(.headline)
                        ForEach(later) { row($0) }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding()
                }
            }
        } else {
            ContentUnavailableView("Vandaag", systemImage: "sun.max",
                                   description: Text("Kies links een bericht om het hier te lezen."))
        }
    }

    private func row(_ o: EventOccurrence) -> some View {
        Button {
            app.agendaDay = o.start
            app.selectedEvent = o
            app.selection = .agenda
        } label: {
            HStack(spacing: 10) {
                RoundedRectangle(cornerRadius: 2)
                    .fill(Color(hex: app.calendar.calendar(o.calendarID)?.colorHex) ?? .accentColor)
                    .frame(width: 3, height: 18)
                Text(o.start.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated)))
                    .foregroundStyle(.secondary)
                    .frame(width: 84, alignment: .leading)
                Text(o.event.summary).lineLimit(1)
                Spacer(minLength: 8)
                Text(Fmt.timeRange(o)).foregroundStyle(.secondary).monospacedDigit()
            }
            .font(.subheadline)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Toon in de agenda")
    }
}
