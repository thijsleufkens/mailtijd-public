import SwiftUI
import MailtijdKit

/// Week- of werkweekweergave zoals in Outlook: dagen als kolommen, hele-dag-afspraken
/// bovenaan (over meerdere dagen als één balk), daaronder een urenraster.
struct WeekTimelineView: View {
    @Environment(AppModel.self) private var app
    let days: [Date]
    let onOpen: (EventOccurrence) -> Void
    var onNew: (Date) -> Void = { _ in }

    private let hourHeight: CGFloat = 48
    private let labelWidth: CGFloat = 54
    private var cal: Calendar { Calendar.current }

    private struct Block: Identifiable {
        let occurrence: EventOccurrence
        let start: Date
        let end: Date
        var column = 0
        var columns = 1
        var id: String { occurrence.id + "|" + String(start.timeIntervalSince1970) }
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            allDayRow
            Divider()
            GeometryReader { geo in
                let colWidth = (geo.size.width - labelWidth) / CGFloat(max(days.count, 1))
                ScrollViewReader { proxy in
                    ScrollView(.vertical) {
                        ZStack(alignment: .topLeading) {
                            grid(colWidth: colWidth)
                            ForEach(Array(days.enumerated()), id: \.offset) { i, day in
                                ForEach(blocks(on: day)) { b in
                                    block(b, day: day, x: labelWidth + CGFloat(i) * colWidth, colWidth: colWidth)
                                }
                            }
                            nowLine(colWidth: colWidth)
                        }
                        .frame(height: hourHeight * 24 + 8)
                    }
                    .task(id: days.first) {
                        try? await Task.sleep(for: .milliseconds(120))
                        proxy.scrollTo(7, anchor: .top)
                    }
                }
            }
        }
    }

    // MARK: - Kop

    private var header: some View {
        HStack(spacing: 0) {
            Text(TimeZone.current.abbreviation() ?? "")
                .font(.caption2).foregroundStyle(.secondary)
                .frame(width: labelWidth)
            ForEach(days, id: \.self) { day in
                let today = cal.isDateInToday(day)
                VStack(alignment: .leading, spacing: 0) {
                    Text(day.formatted(.dateTime.weekday(.abbreviated)))
                        .font(.caption).foregroundStyle(.secondary)
                    Text(day.formatted(.dateTime.day()))
                        .font(.title3.weight(today ? .bold : .regular))
                        .foregroundStyle(today ? Color.accentColor : .primary)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .frame(maxWidth: .infinity, alignment: .leading)
                .overlay(alignment: .leading) { Rectangle().fill(Color.primary.opacity(0.1)).frame(width: 1) }
                .contentShape(Rectangle())
                .onTapGesture(count: 2) { onNew(cal.date(bySettingHour: 9, minute: 0, second: 0, of: day) ?? day) }
            }
        }
    }

    /// Hele-dag-afspraken: één balk per afspraak over de dagen die hij beslaat.
    private var allDayRow: some View {
        let bars = allDayBars
        return GeometryReader { geo in
            let colWidth = (geo.size.width - labelWidth) / CGFloat(max(days.count, 1))
            ZStack(alignment: .topLeading) {
                Text("Hele dag").font(.caption2).foregroundStyle(.secondary)
                    .frame(width: labelWidth - 4, alignment: .trailing)
                    .padding(.top, 5)
                ForEach(Array(bars.enumerated()), id: \.offset) { row, bar in
                    let color = Color(hex: app.calendar.calendar(bar.o.calendarID)?.colorHex) ?? .accentColor
                    Button { onOpen(bar.o) } label: {
                        Text(bar.o.event.summary)
                            .font(.caption.weight(.medium))
                            .lineLimit(1)
                            .padding(.horizontal, 8)
                            .frame(width: max(colWidth * CGFloat(bar.span) - 4, 20), height: 20, alignment: .leading)
                            .background(color.opacity(0.35), in: RoundedRectangle(cornerRadius: 4))
                    }
                    .buttonStyle(.plain)
                    .opensEventWindowOnDoubleClick(bar.o)
                    .offset(x: labelWidth + CGFloat(bar.first) * colWidth + 2, y: CGFloat(row) * 22 + 3)
                }
            }
        }
        .frame(height: max(26, CGFloat(bars.count) * 22 + 6))
    }

    private var allDayBars: [(o: EventOccurrence, first: Int, span: Int)] {
        var seen = Set<String>()
        var out: [(EventOccurrence, Int, Int)] = []
        for (i, day) in days.enumerated() {
            for o in app.calendar.occurrences(on: day) where o.event.isAllDay && seen.insert(o.id).inserted {
                var span = 1
                while i + span < days.count, app.calendar.occurrences(on: days[i + span]).contains(where: { $0.id == o.id }) { span += 1 }
                out.append((o, i, span))
            }
        }
        return out
    }

    // MARK: - Raster

    private func grid(colWidth: CGFloat) -> some View {
        VStack(spacing: 0) {
            ForEach(0..<24, id: \.self) { h in
                HStack(alignment: .top, spacing: 0) {
                    Text(String(format: "%02d", h))
                        .font(.caption2).foregroundStyle(.secondary)
                        .frame(width: labelWidth - 6, alignment: .trailing)
                        .padding(.trailing, 6)
                        .offset(y: h == 0 ? 0 : -7)
                    ZStack(alignment: .top) {
                        // Werkuren iets lichter, zoals in Outlook.
                        Rectangle().fill((8..<18).contains(h) ? Color.accentColor.opacity(0.04) : Color.clear)
                        Rectangle().fill(Color.primary.opacity(0.12)).frame(height: 1)
                    }
                }
                .frame(height: hourHeight)
                .id(h)
            }
        }
        .overlay(alignment: .topLeading) {
            ForEach(days.indices, id: \.self) { i in
                Rectangle().fill(Color.primary.opacity(0.1)).frame(width: 1, height: hourHeight * 24)
                    .offset(x: labelWidth + CGFloat(i) * colWidth)
            }
        }
    }

    private func blocks(on day: Date) -> [Block] {
        let dayStart = cal.startOfDay(for: day)
        let dayEnd = cal.date(byAdding: .day, value: 1, to: dayStart)!
        var items = app.calendar.occurrences(on: day).filter { !$0.event.isAllDay }.compactMap { o -> Block? in
            let s = max(o.start, dayStart)
            let e = min(max(o.end, o.start.addingTimeInterval(30 * 60)), dayEnd)
            return e > s ? Block(occurrence: o, start: s, end: e) : nil
        }.sorted { $0.start < $1.start }
        // Overlap: greedy kolommen per groep, zoals in de dagweergave.
        var columnEnds: [Date] = []
        var groupStart = 0
        func close(_ upTo: Int) {
            for k in groupStart..<upTo { items[k].columns = max(columnEnds.count, 1) }
        }
        for i in items.indices {
            if let last = columnEnds.max(), items[i].start < last {
                if let c = columnEnds.firstIndex(where: { $0 <= items[i].start }) { columnEnds[c] = items[i].end; items[i].column = c }
                else { columnEnds.append(items[i].end); items[i].column = columnEnds.count - 1 }
            } else {
                close(i)
                columnEnds = [items[i].end]
                groupStart = i
                items[i].column = 0
            }
        }
        close(items.count)
        return items
    }

    private func block(_ b: Block, day: Date, x: CGFloat, colWidth: CGFloat) -> some View {
        let dayStart = cal.startOfDay(for: day)
        let y = CGFloat(b.start.timeIntervalSince(dayStart) / 3600) * hourHeight
        let h = max(CGFloat(b.end.timeIntervalSince(b.start) / 3600) * hourHeight, 20)
        let w = (colWidth - 4) / CGFloat(b.columns)
        let color = Color(hex: app.calendar.calendar(b.occurrence.calendarID)?.colorHex) ?? .accentColor
        let selected = app.selectedEvent?.id == b.occurrence.id
        return Button { onOpen(b.occurrence) } label: {
            HStack(spacing: 0) {
                Rectangle().fill(color).frame(width: 3)
                VStack(alignment: .leading, spacing: 0) {
                    Text(b.occurrence.event.summary).font(.caption.weight(.semibold)).lineLimit(h > 34 ? 2 : 1)
                    if h > 34 {
                        Text(b.occurrence.start.formatted(date: .omitted, time: .shortened))
                            .font(.caption2).foregroundStyle(.secondary)
                    }
                }
                .padding(.horizontal, 4).padding(.vertical, 2)
                Spacer(minLength: 0)
            }
            .frame(width: max(w - 2, 20), height: h - 2, alignment: .topLeading)
            .background(color.opacity(selected ? 0.4 : 0.2), in: RoundedRectangle(cornerRadius: 4))
            .clipShape(RoundedRectangle(cornerRadius: 4))
        }
        .buttonStyle(.plain)
        .opensEventWindowOnDoubleClick(b.occurrence)
        .offset(x: x + 2 + CGFloat(b.column) * w, y: y + 1)
    }

    private func nowLine(colWidth: CGFloat) -> some View {
        TimelineView(.periodic(from: .now, by: 60)) { ctx in
            if let i = days.firstIndex(where: { cal.isDate($0, inSameDayAs: ctx.date) }) {
                let y = CGFloat(ctx.date.timeIntervalSince(cal.startOfDay(for: ctx.date)) / 3600) * hourHeight
                Rectangle().fill(Color.red).frame(width: colWidth, height: 2)
                    .offset(x: labelWidth + CGFloat(i) * colWidth, y: y)
                    .accessibilityHidden(true)
            }
        }
    }
}

/// Klein maandoverzicht om een dag te kiezen, zoals links in Outlook. De gekozen week
/// (of dag) is gemarkeerd; een stip onder een dag betekent dat er iets gepland staat.
struct MiniMonthView: View {
    @Environment(AppModel.self) private var app
    @Binding var selected: Date
    /// Aantal dagen dat gemarkeerd wordt vanaf het begin van de week (7, 5 of 1).
    var highlightDays: Int = 7
    @State private var month = Date()

    private var cal: Calendar {
        var c = Calendar.current
        c.firstWeekday = 2
        return c
    }

    private var gridDays: [Date] {
        let first = cal.date(from: cal.dateComponents([.year, .month], from: month))!
        let offset = (cal.component(.weekday, from: first) + 5) % 7
        let start = cal.date(byAdding: .day, value: -offset, to: first)!
        return (0..<42).map { cal.date(byAdding: .day, value: $0, to: start)! }
    }

    private func highlighted(_ d: Date) -> Bool {
        if highlightDays == 1 { return cal.isDate(d, inSameDayAs: selected) }
        guard let week = cal.dateInterval(of: .weekOfYear, for: selected) else { return false }
        let end = cal.date(byAdding: .day, value: highlightDays, to: week.start)!
        return d >= week.start && d < end
    }

    var body: some View {
        VStack(spacing: 6) {
            HStack {
                Text(month.formatted(.dateTime.month(.wide).year())).font(.headline)
                Spacer()
                Button { shift(-1) } label: { Image(systemName: "chevron.left") }
                    .accessibilityLabel("Vorige maand")
                Button { shift(1) } label: { Image(systemName: "chevron.right") }
                    .accessibilityLabel("Volgende maand")
            }
            .buttonStyle(.borderless)
            let symbols = ["M", "D", "W", "D", "V", "Z", "Z"]
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 0), count: 7), spacing: 2) {
                ForEach(symbols.indices, id: \.self) { i in
                    Text(symbols[i]).font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                }
                ForEach(gridDays, id: \.self) { d in
                    let inMonth = cal.isDate(d, equalTo: month, toGranularity: .month)
                    let today = cal.isDateInToday(d)
                    Button { selected = d } label: {
                        VStack(spacing: 1) {
                            Text(d.formatted(.dateTime.day()))
                                .font(.caption.weight(today ? .bold : .regular))
                                .foregroundStyle(today ? Color.white : (inMonth ? Color.primary : Color.secondary))
                                .frame(width: 24, height: 22)
                                .background(today ? Color.accentColor : Color.clear, in: Circle())
                            Circle().fill(app.calendar.occurrences(on: d).isEmpty ? Color.clear : Color.secondary)
                                .frame(width: 3, height: 3)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 1)
                        .background(highlighted(d) ? Color.accentColor.opacity(0.18) : Color.clear, in: RoundedRectangle(cornerRadius: 5))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(d.formatted(date: .complete, time: .omitted))
                }
            }
        }
        .onAppear { month = selected }
        .onChange(of: selected) { _, d in
            if !cal.isDate(d, equalTo: month, toGranularity: .month) { month = d }
        }
    }

    private func shift(_ n: Int) {
        if let m = cal.date(byAdding: .month, value: n, to: month) { month = m }
    }
}

/// Middelste kolom bij de agenda (iPad/Mac): maandoverzicht en wat er de komende dagen staat.
struct AgendaSidebar: View {
    @Environment(AppModel.self) private var app
    @Environment(\.openURL) private var openURL

    var body: some View {
        @Bindable var app = app
        List {
            Section {
                MiniMonthView(selected: $app.agendaDay, highlightDays: app.agendaMode.highlightDays)
                    .padding(.vertical, 4)
                Button("Vandaag") { app.agendaDay = Date() }
                    .keyboardShortcut("t", modifiers: [.command])
            }
            Section("Komende afspraken") {
                let upcoming = app.calendar.occurrences.filter { $0.end > Date() }.prefix(8)
                if upcoming.isEmpty {
                    Text("Niets gepland").foregroundStyle(.secondary)
                }
                ForEach(Array(upcoming)) { o in
                    let link = o.event.meetingLink
                    HStack(alignment: .top, spacing: 8) {
                        Button {
                            app.agendaDay = o.start
                            app.selectedEvent = o
                        } label: {
                            HStack(alignment: .top, spacing: 8) {
                                RoundedRectangle(cornerRadius: 2)
                                    .fill(Color(hex: app.calendar.calendar(o.calendarID)?.colorHex) ?? .accentColor)
                                    .frame(width: 3)
                                VStack(alignment: .leading, spacing: 1) {
                                    HStack(spacing: 4) {
                                        Text(o.event.summary).lineLimit(1)
                                        if link != nil {
                                            Image(systemName: "video")
                                                .font(.caption2)
                                                .foregroundStyle(.secondary)
                                        }
                                    }
                                    Text(Fmt.timeRange(o) + " · " + o.start.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated)))
                                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                }
                            }
                        }
                        .buttonStyle(.plain)
                        if let link {
                            // Vanaf 10 minuten voor de start tot het einde: compact deelnemen.
                            TimelineView(.periodic(from: .now, by: 30)) { context in
                                if context.date >= o.start.addingTimeInterval(-10 * 60), context.date <= o.end {
                                    Button {
                                        openURL(link.url)
                                    } label: {
                                        Label("Deelnemen", systemImage: "video.fill")
                                    }
                                    .buttonStyle(.borderedProminent)
                                    .controlSize(.small)
                                }
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle("Agenda")
    }
}
