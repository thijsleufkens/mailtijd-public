import SwiftUI
import MailtijdKit

/// Dagweergave: hele-dag-afspraken als capsules bovenaan, daaronder een
/// urenraster (0–24, 60 pt per uur) met afspraken als blokken. Overlappende
/// afspraken komen naast elkaar te staan in kolommen.
struct DayTimelineView: View {
    @Environment(AppModel.self) private var app
    let day: Date

    @State private var detailItem: EventOccurrence?
    @Environment(\.eventDetailInline) private var inline

    private func open(_ o: EventOccurrence) {
        if inline { app.selectedEvent = o } else { detailItem = o }
    }

    private let hourHeight: CGFloat = 60
    private let labelWidth: CGFloat = 40
    private let labelSpacing: CGFloat = 8

    /// Een afspraak geknipt op de daggrenzen.
    private struct TimedItem {
        let occurrence: EventOccurrence
        let start: Date
        let end: Date
    }

    private struct PlacedItem: Identifiable {
        let item: TimedItem
        let column: Int
        let columns: Int
        var id: String { item.occurrence.id }
    }

    private var cal: Calendar { Calendar.current }
    private var dayStart: Date { cal.startOfDay(for: day) }
    private var dayEnd: Date { cal.date(byAdding: .day, value: 1, to: dayStart)! }
    private var isToday: Bool { cal.isDateInToday(day) }

    private var allDayItems: [EventOccurrence] {
        app.calendar.occurrences(on: day).filter { $0.event.isAllDay }
    }

    /// Afspraken die over middernacht lopen worden op de dag afgeknipt;
    /// een afspraak zonder duur krijgt een half uur schermruimte.
    private var timedItems: [TimedItem] {
        app.calendar.occurrences(on: day).filter { !$0.event.isAllDay }.compactMap { o in
            let s = max(o.start, dayStart)
            let e = min(max(o.end, o.start.addingTimeInterval(30 * 60)), dayEnd)
            guard e > s else { return nil }
            return TimedItem(occurrence: o, start: s, end: e)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            if !allDayItems.isEmpty {
                allDayStrip
            }
            GeometryReader { geo in
                ScrollViewReader { proxy in
                    ScrollView(.vertical) {
                        ZStack(alignment: .topLeading) {
                            grid
                            ForEach(layout(timedItems)) { p in
                                eventBlock(p, width: geo.size.width)
                            }
                            if isToday {
                                nowLine(width: geo.size.width)
                            }
                        }
                    }
                    .task {
                        // Scroll bij verschijnen naar 07:00 (of het huidige uur als dat later is).
                        try? await Task.sleep(for: .milliseconds(150))
                        let hour = isToday ? max(7, cal.component(.hour, from: Date())) : 7
                        proxy.scrollTo(hour, anchor: .top)
                    }
                }
            }
        }
        .sheet(item: $detailItem) { EventDetailView(occurrence: $0) }
    }

    // MARK: - Hele dag

    private var allDayStrip: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 6) {
                ForEach(allDayItems) { o in
                    let color = Color(hex: app.calendar.calendar(o.calendarID)?.colorHex) ?? .accentColor
                    Button {
                        open(o)
                    } label: {
                        Text(o.event.summary)
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(color, in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
        }
    }

    // MARK: - Raster

    private var grid: some View {
        VStack(spacing: 0) {
            ForEach(0..<24, id: \.self) { h in
                hourRow(h)
            }
            HStack(alignment: .center, spacing: labelSpacing) {
                Text("24:00")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .frame(width: labelWidth, alignment: .trailing)
                Rectangle()
                    .fill(Color.primary.opacity(0.15))
                    .frame(height: 1)
            }
            // Ruimte onderaan zodat een blok rond middernacht niet afknelt.
            Rectangle()
                .fill(Color.clear)
                .frame(height: 30)
        }
    }

    private func hourRow(_ hour: Int) -> some View {
        HStack(alignment: .top, spacing: labelSpacing) {
            Text(String(format: "%02d:00", hour))
                .font(.caption2)
                .foregroundStyle(.secondary)
                .frame(width: labelWidth, alignment: .trailing)
                .offset(y: hour == 0 ? 0 : -7)
            Rectangle()
                .fill(Color.primary.opacity(0.15))
                .frame(height: 1)
        }
        .frame(height: hourHeight, alignment: .top)
        .id(hour)
    }

    // MARK: - Afspraken

    /// Greedy kolomindeling: sorteer op start en wijs elke afspraak de eerste
    /// kolom toe waarvan de laatste afspraak al afgelopen is. De breedte is de
    /// totale breedte gedeeld door het aantal kolommen in die overlap-groep.
    private func layout(_ items: [TimedItem]) -> [PlacedItem] {
        let sorted = items.sorted { $0.start < $1.start }
        var placed: [PlacedItem] = []
        var columnEnds: [Date] = []
        var groupStart = 0

        func closeGroup() {
            let count = max(columnEnds.count, 1)
            for i in groupStart..<placed.count {
                placed[i] = PlacedItem(item: placed[i].item, column: placed[i].column, columns: count)
            }
        }

        for item in sorted {
            if let lastEnd = columnEnds.max(), item.start < lastEnd {
                if let col = columnEnds.firstIndex(where: { $0 <= item.start }) {
                    columnEnds[col] = item.end
                    placed.append(PlacedItem(item: item, column: col, columns: 1))
                } else {
                    columnEnds.append(item.end)
                    placed.append(PlacedItem(item: item, column: columnEnds.count - 1, columns: 1))
                }
            } else {
                closeGroup()
                columnEnds = [item.end]
                groupStart = placed.count
                placed.append(PlacedItem(item: item, column: 0, columns: 1))
            }
        }
        closeGroup()
        return placed
    }

    private func eventBlock(_ p: PlacedItem, width: CGFloat) -> some View {
        let o = p.item.occurrence
        let color = Color(hex: app.calendar.calendar(o.calendarID)?.colorHex) ?? .accentColor
        let y = CGFloat(p.item.start.timeIntervalSince(dayStart) / 3600) * hourHeight
        let h = max(CGFloat(p.item.end.timeIntervalSince(p.item.start) / 3600) * hourHeight, 26)
        let columns = CGFloat(max(p.columns, 1))
        let available = width - labelWidth - labelSpacing - 16
        let w = available / columns
        let x = labelWidth + labelSpacing + CGFloat(p.column) * w
        return Button {
            open(o)
        } label: {
            HStack(spacing: 0) {
                Rectangle()
                    .fill(color)
                    .frame(width: 3)
                VStack(alignment: .leading, spacing: 1) {
                    Text(o.event.summary)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                    Text("\(p.item.start.formatted(date: .omitted, time: .shortened)) – \(p.item.end.formatted(date: .omitted, time: .shortened))")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 4)
                Spacer(minLength: 0)
            }
            .frame(width: max(w - 4, 44), height: h, alignment: .topLeading)
            .background(color.opacity(0.18), in: RoundedRectangle(cornerRadius: 6))
            .clipShape(RoundedRectangle(cornerRadius: 6))
        }
        .buttonStyle(.plain)
        .opensEventWindowOnDoubleClick(o)
        .offset(x: x, y: y)
    }

    /// Rode lijn op de huidige tijd, alleen als `day` vandaag is.
    private func nowLine(width: CGFloat) -> some View {
        TimelineView(.periodic(from: .now, by: 60)) { context in
            let y = CGFloat(context.date.timeIntervalSince(dayStart) / 3600) * hourHeight
            if y >= 0 && y <= hourHeight * 24 {
                ZStack(alignment: .leading) {
                    Rectangle()
                        .fill(Color.red)
                        .frame(height: 2)
                    Circle()
                        .fill(Color.red)
                        .frame(width: 8, height: 8)
                        .offset(x: -4)
                }
                .frame(width: width - labelWidth - labelSpacing - 8)
                .offset(x: labelWidth + labelSpacing, y: y)
                .accessibilityHidden(true)
            }
        }
    }
}
