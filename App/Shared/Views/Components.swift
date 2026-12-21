import SwiftUI
import MailtijdKit
#if os(macOS)
import AppKit
#endif

/// Rond avatar met initialen; kleur is stabiel per adres.
struct Avatar: View {
    let address: EmailAddress?
    var size: CGFloat = 40

    private static let palette: [Color] = [.blue, .indigo, .purple, .pink, .orange, .teal, .green, .mint, .cyan, .brown]

    var initials: String {
        guard let a = address else { return "?" }
        let parts = a.displayName.split(whereSeparator: { $0 == " " || $0 == "." || $0 == "-" }).filter { !$0.isEmpty }
        let letters = parts.count >= 2 ? [parts.first!.first!, parts.last!.first!] : Array(a.displayName.prefix(2))
        return String(letters).uppercased()
    }

    var color: Color {
        let key = address?.address.lowercased() ?? ""
        var h: UInt32 = 5381
        for b in key.utf8 { h = (h &* 33) &+ UInt32(b) }
        return Self.palette[Int(h % UInt32(Self.palette.count))]
    }

    var body: some View {
        Text(initials)
            .font(.system(size: size * 0.38, weight: .semibold, design: .rounded))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(color.gradient, in: Circle())
            .accessibilityHidden(true)
    }
}

enum Fmt {
    static func listDate(_ d: Date, now: Date = Date()) -> String {
        let cal = Calendar.current
        if cal.isDateInToday(d) { return d.formatted(date: .omitted, time: .shortened) }
        if cal.isDateInYesterday(d) { return "Gisteren" }
        if let days = cal.dateComponents([.day], from: d, to: now).day, days < 7 {
            return d.formatted(.dateTime.weekday(.wide)).firstUppercased
        }
        if cal.component(.year, from: d) == cal.component(.year, from: now) {
            return d.formatted(.dateTime.day().month(.abbreviated))
        }
        return d.formatted(.dateTime.day().month(.abbreviated).year())
    }

    static func dayHeader(_ d: Date) -> String {
        let cal = Calendar.current
        if cal.isDateInToday(d) { return "Vandaag" }
        if cal.isDateInYesterday(d) { return "Gisteren" }
        if cal.isDateInTomorrow(d) { return "Morgen" }
        return d.formatted(.dateTime.weekday(.wide).day().month(.wide)).firstUppercased
    }

    static func timeRange(_ o: EventOccurrence) -> String {
        if o.event.isAllDay { return "Hele dag" }
        return "\(o.start.formatted(date: .omitted, time: .shortened)) – \(o.end.formatted(date: .omitted, time: .shortened))"
    }

    static func relative(_ d: Date, now: Date = Date()) -> String {
        let mins = Int(d.timeIntervalSince(now) / 60)
        if mins <= 0 { return "nu bezig" }
        if mins < 60 { return "over \(mins) min" }
        let h = mins / 60
        return h == 1 ? "over 1 uur" : "over \(h) uur"
    }

    static func size(_ bytes: Int) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
    }
}

extension String {
    /// "maandag 21 december" → "Maandag 21 december" (`capitalized` maakt er ook "December" van).
    var firstUppercased: String { prefix(1).uppercased() + dropFirst() }
}

extension Color {
    /// "#0082C9FF" of "#0082C9" uit CalDAV.
    init?(hex: String?) {
        guard var h = hex?.trimmingCharacters(in: .whitespaces), h.hasPrefix("#") else { return nil }
        h.removeFirst()
        if h.count == 8 { h = String(h.prefix(6)) }
        guard h.count == 6, let v = UInt32(h, radix: 16) else { return nil }
        self.init(red: Double((v >> 16) & 0xFF) / 255, green: Double((v >> 8) & 0xFF) / 255, blue: Double(v & 0xFF) / 255)
    }
}

/// Kaart bovenaan de inbox: wat is je volgende afspraak, met één tik naar de videolink.
struct NextMeetingCard: View {
    let occurrence: EventOccurrence
    let color: Color
    @Environment(\.openURL) private var openURL

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { context in
            HStack(spacing: 12) {
                RoundedRectangle(cornerRadius: 3)
                    .fill(color)
                    .frame(width: 5)
                VStack(alignment: .leading, spacing: 2) {
                    Text(Fmt.relative(occurrence.start, now: context.date).uppercased())
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(color)
                    Text(occurrence.event.summary)
                        .font(.headline)
                        .lineLimit(1)
                    Text([Fmt.timeRange(occurrence), occurrence.event.location].compactMap { $0 }.joined(separator: " · "))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
                if let url = occurrence.event.conferenceURL {
                    Button {
                        openURL(url)
                    } label: {
                        Label("Deelnemen", systemImage: "video.fill")
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(color)
                }
            }
            .padding(12)
            .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 18))
        }
    }
}

/// "Gearchiveerd · Ongedaan maken"-balk onderaan.
struct UndoBar: View {
    @Bindable var mail: MailStore

    var body: some View {
        if let undo = mail.undo {
            HStack(spacing: 12) {
                Text(undo.label)
                    .lineLimit(1)
                Button("Ongedaan maken") { mail.performUndo() }
                    .buttonStyle(.plain)
                    .fontWeight(.semibold)
                    .foregroundStyle(Color.accentColor)
            }
            .font(.callout)
            .padding(.horizontal, 14)
            .padding(.vertical, 7)
            .glassEffect(.regular, in: Capsule())
            .fixedSize()
            .transition(.move(edge: .bottom).combined(with: .opacity))
            .task(id: undo.label) {
                try? await Task.sleep(for: .seconds(6))
                withAnimation { mail.undo = nil }
            }
        }
    }
}

/// Foutmelding die je weg kunt tikken.
struct ErrorBanner: View {
    let message: String
    let dismiss: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
            Text(message)
                .font(.subheadline)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button(action: dismiss) {
                Image(systemName: "xmark")
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Sluiten")
        }
        .padding(12)
        .glassEffect(.regular.tint(.orange.opacity(0.15)), in: RoundedRectangle(cornerRadius: 14))
        .padding(.horizontal)
    }
}

extension View {
    /// Een sheet op de Mac krijgt zijn maat van de inhoud; een List of Form heeft geen
    /// eigen hoogte en klapt dan in tot alleen de knoppen. Op iOS doet dit niets.
    @ViewBuilder
    func macSheetSize(minWidth: CGFloat = 460, minHeight: CGFloat = 520, enabled: Bool = true) -> some View {
        #if os(macOS)
        if enabled { frame(minWidth: minWidth, minHeight: minHeight) } else { self }
        #else
        self
        #endif
    }
}

extension EnvironmentValues {
    /// Waar: afspraakdetails gaan naar het rechterdeel van de split view in plaats van een sheet.
    @Entry var eventDetailInline: Bool = false
}

extension View {
    /// Op de Mac lijnt een gegroepeerd formulier invoervelden rechts uit; dat voelt raar
    /// bij typen (de cursor begint rechts). Hiermee beginnen ze links, zoals in Mail.
    func leadingFields() -> some View {
        multilineTextAlignment(.leading)
    }

    /// Rij met label links en een invoerveld dat links begint en de rest van de rij vult
    /// (op de Mac; op iOS gewoon het veld met zijn eigen label).
    @ViewBuilder
    func formRow(_ label: String) -> some View {
        #if os(macOS)
        LabeledContent(label) { formTextField() }
        #else
        self
        #endif
    }

    /// Invoerveld dat links begint en de hele rij vult. Op de Mac zet een gegroepeerd
    /// formulier een veld anders als "waarde" rechts in de rij, met de cursor rechts.
    @ViewBuilder
    func formTextField() -> some View {
        #if os(macOS)
        self.labelsHidden()
            .textFieldStyle(.plain)
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        #else
        self
        #endif
    }
}

/// Formulier dat op de Mac geen `Form` is: daar zet een gegroepeerd formulier elk
/// invoerveld rechts in de rij (cursor rechts). Zelfde blokken, maar velden beginnen links.
struct AdaptiveForm<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        #if os(macOS)
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                ForEach(sections: content) { section in
                    VStack(alignment: .leading, spacing: 6) {
                        if !section.header.isEmpty {
                            section.header
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.secondary)
                                .padding(.leading, 4)
                        }
                        if !section.content.isEmpty {
                            VStack(alignment: .leading, spacing: 0) {
                                ForEach(section.content) { row in
                                    row
                                        .padding(.horizontal, 12)
                                        .padding(.vertical, 8)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                    if row.id != section.content.last?.id {
                                        Divider().padding(.leading, 12)
                                    }
                                }
                            }
                            .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 10))
                            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.primary.opacity(0.08)))
                        }
                        if !section.footer.isEmpty {
                            section.footer
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .padding(.leading, 4)
                        }
                    }
                }
            }
            .padding(20)
        }
        #else
        Form { content }
        #endif
    }
}

#if os(macOS)
/// Geeft het NSWindow waarin een view staat.
struct WindowAccessor: NSViewRepresentable {
    let onWindow: (NSWindow) -> Void
    func makeNSView(context: Context) -> NSView {
        let v = NSView()
        DispatchQueue.main.async { if let w = v.window { onWindow(w) } }
        return v
    }
    func updateNSView(_ v: NSView, context: Context) {}
}

/// Vraagt de view of een venster dicht mag (rode knop, ⌘W). Zet zichzelf als delegate
/// en stuurt al het andere door naar de delegate van SwiftUI.
final class WindowCloseGuard: NSObject, NSWindowDelegate {
    var allowClose = false
    private var shouldClose: () -> Bool = { true }
    private weak var original: NSWindowDelegate?
    private(set) weak var window: NSWindow?

    /// Sluit het venster zonder nog iets te vragen.
    func closeNow() {
        allowClose = true
        DispatchQueue.main.async { [weak self] in self?.window?.close() }
    }

    func attach(to window: NSWindow, shouldClose: @escaping () -> Bool) {
        self.shouldClose = shouldClose
        self.window = window
        guard window.delegate !== self else { return }
        original = window.delegate
        window.delegate = self
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if allowClose { return original?.windowShouldClose?(sender) ?? true }
        guard shouldClose() else { return false }
        return original?.windowShouldClose?(sender) ?? true
    }

    override func responds(to aSelector: Selector!) -> Bool {
        super.responds(to: aSelector) || (original?.responds(to: aSelector) ?? false)
    }

    override func forwardingTarget(for aSelector: Selector!) -> Any? {
        if let o = original, o.responds(to: aSelector) { return o }
        return super.forwardingTarget(for: aSelector)
    }
}
#endif

/// Dubbelklik op een afspraak: details in een eigen venster (Mac). De gewone klik blijft
/// de afspraak in het paneel rechts tonen.
private struct EventDoubleClick: ViewModifier {
    @Environment(AppModel.self) private var app
    @Environment(\.openWindow) private var openWindow
    let occurrence: EventOccurrence

    func body(content: Content) -> some View {
        #if os(macOS)
        content.simultaneousGesture(TapGesture(count: 2).onEnded {
            app.eventWindows[occurrence.id] = occurrence
            openWindow(id: "event", value: occurrence.id)
        })
        #else
        content
        #endif
    }
}

extension View {
    func opensEventWindowOnDoubleClick(_ o: EventOccurrence) -> some View {
        modifier(EventDoubleClick(occurrence: o))
    }
}
