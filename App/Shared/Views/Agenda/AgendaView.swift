import SwiftUI
import MailtijdKit

/// Agenda-scherm: weekstrook bovenaan, daaronder een dag-tijdlijn of een lijst
/// van 21 dagen. Tik op een afspraak voor het detail, met "+" voor een nieuwe.
struct AgendaView: View {
    @Environment(AppModel.self) private var app

    @State private var selectedDay = Date()
    @State private var detailItem: EventOccurrence?
    @State private var newEventDay: Date?
    @Environment(\.eventDetailInline) private var inline

    private func newEvent(_ at: Date) {
        newEventDay = at
        showingEditor = true
    }

    private func open(_ o: EventOccurrence) {
        if inline { app.selectedEvent = o } else { detailItem = o }
    }
    @State private var showingEditor = false

    /// Op de iPhone geen weekweergaven: daar is het scherm te smal.
    private var modes: [AgendaMode] { inline ? AgendaMode.allCases : [.day, .list] }
    private var mode: AgendaMode { modes.contains(app.agendaMode) ? app.agendaMode : .day }

    private var title: String {
        switch mode {
        case .workweek, .week:
            let days = mode == .week ? weekDays : Array(weekDays.prefix(5))
            let f = Date.FormatStyle().day()
            return "\(days.first!.formatted(f)) – \(days.last!.formatted(.dateTime.day().month(.wide).year()))"
        default:
            return selectedDay.formatted(.dateTime.month(.wide).year())
        }
    }

    private func step(_ n: Int) {
        let unit: Calendar.Component = mode == .day ? .day : .weekOfYear
        if let d = cal.date(byAdding: unit, value: n, to: selectedDay) { selectedDay = d }
    }

    private struct DaySection: Identifiable {
        let day: Date
        let items: [EventOccurrence]
        var id: Date { day }
    }

    private var cal: Calendar { Calendar.current }

    /// De 7 dagen (ma–zo) van de week van `selectedDay`.
    private var weekDays: [Date] {
        let start = cal.startOfDay(for: selectedDay)
        let daysSinceMonday = (cal.component(.weekday, from: start) + 5) % 7
        let monday = cal.date(byAdding: .day, value: -daysSinceMonday, to: start)!
        return (0..<7).map { cal.date(byAdding: .day, value: $0, to: monday)! }
    }

    /// De 21 dagen vanaf `selectedDay`, alleen dagen met afspraken.
    private var sections: [DaySection] {
        let start = cal.startOfDay(for: selectedDay)
        return (0..<21).compactMap { offset in
            let day = cal.date(byAdding: .day, value: offset, to: start)!
            let items = app.calendar.occurrences(on: day)
            return items.isEmpty ? nil : DaySection(day: day, items: items)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            if let error = app.calendar.lastError {
                ErrorBanner(message: error) { app.calendar.lastError = nil }
                    .padding(.top, 8)
            }
            if !inline { weekStrip }
            Picker("Weergave", selection: Binding(get: { mode }, set: { app.agendaMode = $0 })) {
                ForEach(modes) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal)
            .padding(.vertical, 8)
            QuickAddBar()
                .padding(.horizontal)
                .padding(.bottom, 8)
            content
        }
        .navigationTitle(title)
        .toolbar {
            if inline {
                ToolbarItemGroup(placement: .navigation) {
                    Button { step(-1) } label: { Label("Vorige", systemImage: "chevron.left") }
                        .keyboardShortcut(.leftArrow, modifiers: .command)
                    Button("Vandaag") { selectedDay = Date() }
                    Button { step(1) } label: { Label("Volgende", systemImage: "chevron.right") }
                        .keyboardShortcut(.rightArrow, modifiers: .command)
                }
            }
            ToolbarItem(placement: .primaryAction) {
                Button {
                    newEventDay = nil
                    showingEditor = true
                } label: {
                    Label("Nieuwe afspraak", systemImage: "plus")
                }
            }
        }
        .sheet(item: $detailItem) { EventDetailView(occurrence: $0) }
        .sheet(isPresented: $showingEditor) {
            EventEditorView(occurrence: nil, day: newEventDay ?? selectedDay)
        }
        .inspector(isPresented: Binding(get: { inline && app.selectedEvent != nil }, set: { if !$0 { app.selectedEvent = nil } })) {
            if let o = app.selectedEvent {
                EventDetailView(occurrence: o, inline: true)
                    .id(o.id)
                    .inspectorColumnWidth(min: 280, ideal: 340, max: 480)
            }
        }
        .onAppear { if inline { selectedDay = app.agendaDay } }
        .onChange(of: app.agendaDay) { _, d in if !cal.isDate(d, inSameDayAs: selectedDay) { selectedDay = d } }
        .onChange(of: selectedDay) { _, d in if !cal.isDate(d, inSameDayAs: app.agendaDay) { app.agendaDay = d } }
        .task(id: selectedDay) {
            await app.calendar.load(around: selectedDay)
        }
        .refreshable {
            await app.calendar.load(around: selectedDay, force: true)
        }
    }

    @ViewBuilder
    private var content: some View {
        switch mode {
        case .day:
            DayTimelineView(day: selectedDay)
        case .workweek:
            WeekTimelineView(days: Array(weekDays.prefix(5)), onOpen: open, onNew: newEvent)
        case .week:
            WeekTimelineView(days: weekDays, onOpen: open, onNew: newEvent)
        case .list:
            listContent
        }
    }

    // MARK: - Weekstrook

    private var weekStrip: some View {
        VStack(spacing: 2) {
            HStack(spacing: 2) {
                Button {
                    shiftWeek(by: -1)
                } label: {
                    Image(systemName: "chevron.left")
                        .font(.subheadline.weight(.semibold))
                        .frame(width: 24, height: 44)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Vorige week")
                ForEach(weekDays, id: \.self) { day in
                    dayButton(day)
                }
                Button {
                    shiftWeek(by: 1)
                } label: {
                    Image(systemName: "chevron.right")
                        .font(.subheadline.weight(.semibold))
                        .frame(width: 24, height: 44)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Volgende week")
            }
            Button {
                selectedDay = Date()
            } label: {
                Text("Vandaag")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(Color.accentColor)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 8)
        .padding(.top, 8)
        .gesture(
            DragGesture(minimumDistance: 40)
                .onEnded { value in
                    if value.translation.width <= -40 { shiftWeek(by: 1) }
                    else if value.translation.width >= 40 { shiftWeek(by: -1) }
                }
        )
    }

    private func dayButton(_ day: Date) -> some View {
        let isSelected = cal.isDate(day, inSameDayAs: selectedDay)
        let isToday = cal.isDateInToday(day)
        let dots = app.calendar.occurrences(on: day).prefix(3).map {
            Color(hex: app.calendar.calendar($0.calendarID)?.colorHex) ?? .accentColor
        }
        return Button {
            selectedDay = day
        } label: {
            VStack(spacing: 3) {
                Text(day.formatted(.dateTime.weekday(.abbreviated)))
                    .font(.caption2.weight(.medium))
                Text(day.formatted(.dateTime.day()))
                    .font(.subheadline.weight(.semibold))
                HStack(spacing: 3) {
                    ForEach(dots.indices, id: \.self) { i in
                        Circle()
                            .fill(dots[i])
                            .frame(width: 5, height: 5)
                    }
                }
                .frame(height: 5)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 6)
            .background {
                if isSelected {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color.accentColor)
                }
            }
            .foregroundStyle(isSelected ? Color.white : (isToday ? Color.accentColor : Color.primary))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Fmt.dayHeader(day))
    }

    private func shiftWeek(by weeks: Int) {
        if let newDay = cal.date(byAdding: .weekOfYear, value: weeks, to: selectedDay) {
            selectedDay = newDay
        }
    }

    // MARK: - Lijst

    private var listContent: some View {
        List {
            ForEach(sections) { section in
                Section(Fmt.dayHeader(section.day)) {
                    ForEach(section.items) { o in
                        Button {
                            open(o)
                        } label: {
                            HStack(alignment: .top, spacing: 10) {
                                RoundedRectangle(cornerRadius: 2)
                                    .fill(Color(hex: app.calendar.calendar(o.calendarID)?.colorHex) ?? .accentColor)
                                    .frame(width: 4)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(o.event.summary)
                                        .font(.headline)
                                        .lineLimit(2)
                                    Text(Fmt.timeRange(o))
                                        .font(.subheadline)
                                        .foregroundStyle(.secondary)
                                    if let location = o.event.location, !location.isEmpty {
                                        Text(location)
                                            .font(.subheadline)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }
                                }
                            }
                            .padding(.vertical, 4)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .overlay {
            if sections.isEmpty {
                ContentUnavailableView("Niets gepland", systemImage: "calendar")
            }
        }
    }
}
