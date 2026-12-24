import SwiftUI
import QuickLook
import MailtijdKit

struct MessageView: View {
    @Environment(AppModel.self) private var app
    let summary: MessageSummary
    @State private var parsed: ParsedMessage?
    @State private var failed = false
    @State private var allowRemote = false
    @State private var htmlHeight: CGFloat = 400
    @State private var previewURL: URL?
    @State private var showDetails = false
    /// Eerdere berichten in hetzelfde gesprek (oudste eerst), als gesprekken aan staan.
    @State private var earlierMessages: [MessageSummary] = []
    /// IDs van uitgeklapte kaarten.
    @State private var expandedCards: Set<String> = []
    /// Geladen inhoud per uitgeklapt bericht.
    @State private var cardContent: [String: ParsedMessage] = [:]
    #if os(macOS)
    /// Zoeken in dit bericht (⌘F).
    @State private var find = MessageFind()
    #endif

    var mail: MailStore { app.mail }

    var body: some View {
        #if os(macOS)
        VStack(spacing: 8) {
            if find.isVisible {
                MessageFindBar(find: find)
                    .padding(.top, 8)
            }
            ScrollViewReader { proxy in
                reader
                    .onChange(of: find.plainParagraph) { _, p in
                        if let p { withAnimation { proxy.scrollTo("mt-p\(p)", anchor: .center) } }
                    }
            }
        }
        .focusedSceneValue(\.messageFind, find)
        .focusedSceneValue(\.messageActions, actions)
        #else
        reader
        #endif
    }

    private var reader: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if !earlierMessages.isEmpty {
                    ForEach(earlierMessages) { m in
                        ThreadMessageCard(
                            message: m,
                            isExpanded: expandedCards.contains(m.id),
                            parsed: cardContent[m.id],
                            onToggle: { toggleCard(m) }
                        )
                    }
                }
                header
                if let parsed {
                    if let ics = parsed.calendarInvite {
                        InviteCard(ics: ics, message: parsed)
                    }
                    if !parsed.visibleAttachments.isEmpty {
                        attachments(parsed.visibleAttachments)
                    }
                    content(parsed)
                } else if failed {
                    ContentUnavailableView("Kon het bericht niet laden", systemImage: "wifi.exclamationmark", description: Text("Controleer de verbinding en probeer het opnieuw."))
                } else {
                    ProgressView()
                        .frame(maxWidth: .infinity)
                        .padding(.top, 40)
                }
            }
            .padding(.vertical)
        }
        .quickLookPreview($previewURL)
        .task(id: summary.id) {
            parsed = nil
            failed = false
            allowRemote = app.account.loadRemoteImagesFrom.contains(senderDomain)
            expandedCards = []
            cardContent = [:]
            #if os(macOS)
            find.close()
            #endif
            async let openTask: () = loadMessage()
            async let threadTask: () = loadThread()
            _ = await (openTask, threadTask)
        }
        .toolbar { toolbar }
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
    }

    private func loadMessage() async {
        parsed = await mail.open(summary)
        failed = parsed == nil
        #if os(macOS)
        if parsed?.html == nil {
            find.webView = nil
            find.plainText = parsed?.plainText
        } else {
            find.plainText = nil
        }
        #endif
    }

    /// Zoekt het gesprek van dit bericht en onthoudt de eerdere berichten.
    private func loadThread() async {
        guard app.account.conversations else {
            earlierMessages = []
            return
        }
        let threads = mail.threads(in: summary.mailbox, category: nil)
        guard let thread = threads.first(where: { $0.messages.contains { $0.id == summary.id } }),
              thread.messages.count > 1 else {
            earlierMessages = []
            return
        }
        earlierMessages = thread.messages.filter { $0.id != summary.id }
    }

    /// Klapt een kaart uit of in; bij uitklappen wordt de inhoud geladen.
    private func toggleCard(_ m: MessageSummary) {
        withAnimation(.snappy) {
            if expandedCards.contains(m.id) {
                expandedCards.remove(m.id)
            } else {
                expandedCards.insert(m.id)
                if cardContent[m.id] == nil {
                    Task {
                        cardContent[m.id] = await mail.open(m)
                    }
                }
            }
        }
    }

    var senderDomain: String {
        summary.from.first?.address.split(separator: "@").last.map { String($0).lowercased() } ?? ""
    }

    // MARK: - Kop

    var header: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(summary.subject.isEmpty ? "(geen onderwerp)" : summary.subject)
                .font(.title2.weight(.semibold))
                .textSelection(.enabled)
            HStack(alignment: .top, spacing: 12) {
                Avatar(address: summary.from.first, size: 44)
                VStack(alignment: .leading, spacing: 2) {
                    HStack {
                        Button {
                            withAnimation(.snappy) { showDetails.toggle() }
                        } label: {
                            Text(summary.from.first?.displayName ?? "(onbekend)")
                                .font(.headline)
                        }
                        .buttonStyle(.plain)
                        Spacer()
                        Text(summary.date.formatted(date: .abbreviated, time: .shortened))
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    Button {
                        withAnimation(.snappy) { showDetails.toggle() }
                    } label: {
                        Text(showDetails ? detailText : "aan \(recipientsShort)")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.leading)
                            .lineLimit(showDetails ? nil : 1)
                    }
                    .buttonStyle(.plain)
                }
            }
            UnsubscribeButton(store: mail, message: unsubscribeSummary)
        }
        .padding(.horizontal)
    }

    /// De samenvatting, aangevuld met de afmeldheaders uit het geopende bericht (oudere
    /// samenvattingen in de cache hebben die nog niet).
    var unsubscribeSummary: MessageSummary {
        var s = summary
        if s.listUnsubscribe == nil, let h = parsed?.headers {
            s.listUnsubscribe = h["List-Unsubscribe"]
            s.listUnsubscribePost = h["List-Unsubscribe-Post"]
        }
        return s
    }

    var recipientsShort: String {
        let names = (summary.to + summary.cc).map { app.account.isMine($0.address) ? "mij" : $0.displayName }
        if names.count <= 2 { return names.joined(separator: " en ") }
        return "\(names[0]), \(names[1]) en \(names.count - 2) anderen"
    }

    var detailText: String {
        var lines = ["Van: " + summary.from.map { "\($0.displayName) <\($0.address)>" }.joined(separator: ", ")]
        if !summary.to.isEmpty { lines.append("Aan: " + summary.to.map(\.address).joined(separator: ", ")) }
        if !summary.cc.isEmpty { lines.append("Cc: " + summary.cc.map(\.address).joined(separator: ", ")) }
        if !summary.replyTo.isEmpty { lines.append("Antwoord naar: " + summary.replyTo.map(\.address).joined(separator: ", ")) }
        return lines.joined(separator: "\n")
    }

    // MARK: - Bijlagen

    func attachments(_ items: [MailAttachment]) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(items) { a in
                    Button {
                        previewURL = write(a)
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: icon(for: a.mimeType))
                                .font(.title3)
                            VStack(alignment: .leading, spacing: 0) {
                                Text(a.filename)
                                    .font(.subheadline.weight(.medium))
                                    .lineLimit(1)
                                Text(Fmt.size(a.data.count))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .frame(maxWidth: 240, alignment: .leading)
                        .glassEffect(.regular.interactive(), in: RoundedRectangle(cornerRadius: 12))
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        if let url = write(a) {
                            ShareLink(item: url) { Label("Deel of bewaar", systemImage: "square.and.arrow.up") }
                        }
                    }
                }
            }
            .padding(.horizontal)
        }
    }

    func icon(for mime: String) -> String {
        if mime.hasPrefix("image/") { return "photo" }
        if mime == "application/pdf" { return "doc.richtext" }
        if mime.contains("spreadsheet") || mime.contains("excel") { return "tablecells" }
        if mime.contains("presentation") || mime.contains("powerpoint") { return "rectangle.on.rectangle" }
        if mime.contains("word") || mime.contains("document") { return "doc.text" }
        if mime == "text/calendar" { return "calendar" }
        if mime.contains("zip") { return "doc.zipper" }
        return "doc"
    }

    func write(_ a: MailAttachment) -> URL? {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("bijlagen/\(summary.cacheKey)", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let safeName = a.filename.replacingOccurrences(of: "/", with: "-")
        let url = dir.appendingPathComponent(safeName)
        do {
            try Data(a.data).write(to: url, options: .atomic)
            return url
        } catch {
            return nil
        }
    }

    // MARK: - Inhoud

    @ViewBuilder
    func content(_ p: ParsedMessage) -> some View {
        if let html = p.html {
            let remote = RemoteContent.count(in: html)
            if remote > 0 && !allowRemote {
                HStack {
                    Label("Externe afbeeldingen geblokkeerd", systemImage: "eye.slash")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Menu("Laden") {
                        Button("Alleen deze keer") { allowRemote = true }
                        Button("Altijd van \(senderDomain)") {
                            app.account.loadRemoteImagesFrom.insert(senderDomain)
                            allowRemote = true
                        }
                    }
                    .font(.footnote.weight(.semibold))
                    .fixedSize()
                }
                .padding(.horizontal)
            }
            htmlView(html, p)
                .frame(height: max(htmlHeight, 120))
                .clipShape(RoundedRectangle(cornerRadius: 16))
                .padding(.horizontal, 8)
        } else {
            plainView(p)
                .padding(.horizontal)
        }
    }

    private func htmlView(_ html: String, _ p: ParsedMessage) -> HTMLMailView {
        #if os(macOS)
        HTMLMailView(html: html, inlineParts: p.attachments.filter(\.isInline), allowRemote: allowRemote, contentHeight: $htmlHeight, find: find)
        #else
        HTMLMailView(html: html, inlineParts: p.attachments.filter(\.isInline), allowRemote: allowRemote, contentHeight: $htmlHeight)
        #endif
    }

    private func plainView(_ p: ParsedMessage) -> PlainTextBody {
        #if os(macOS)
        PlainTextBody(text: p.plainText ?? "", find: find)
        #else
        PlainTextBody(text: p.plainText ?? "")
        #endif
    }

    // MARK: - Acties

    #if os(macOS)
    /// Voor het menu "Bericht" (⌘R, ⇧⌘R, ⇧⌘F, ⌘U, ⇧⌘L, ⌘E, ⌘⌫).
    var actions: MessageActions {
        let p = parsed
        let m = summary
        let store = mail
        return MessageActions(
            isRead: m.isSeen,
            isFlagged: m.isFlagged,
            canArchive: store.mailbox(.archive) != nil,
            reply: p.map { p in { app.reply(to: m, parsed: p, all: false) } },
            replyAll: p.map { p in { app.reply(to: m, parsed: p, all: true) } },
            forward: p.map { p in { app.forward(p) } },
            print: p.map { p in { [allowRemote] in MessagePrinter.print(m, parsed: p, allowRemote: allowRemote) } },
            toggleRead: { Task { await store.apply(.markRead(!m.isSeen), to: [m]) } },
            toggleFlag: { Task { await store.apply(.flag(!m.isFlagged), to: [m]) } },
            archive: { Task { await store.apply(.archive, to: [m]) } },
            trash: { Task { await store.apply(.trash, to: [m]) } }
        )
    }
    #endif

    @ToolbarContentBuilder
    var toolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            if let p = parsed {
                Menu {
                    Button("Beantwoord", systemImage: "arrowshape.turn.up.left") { app.reply(to: summary, parsed: p, all: false) }
                    Button("Allen beantwoorden", systemImage: "arrowshape.turn.up.left.2") { app.reply(to: summary, parsed: p, all: true) }
                    Button("Stuur door", systemImage: "arrowshape.turn.up.right") { app.forward(p) }
                    Divider()
                    Button("Druk af…", systemImage: "printer") { MessagePrinter.print(summary, parsed: p, allowRemote: allowRemote) }
                } label: {
                    Label("Beantwoord", systemImage: "arrowshape.turn.up.left")
                } primaryAction: {
                    app.reply(to: summary, parsed: p, all: false)
                }
            }
            Button {
                Task { await mail.apply(.flag(!summary.isFlagged), to: [summary]) }
            } label: {
                Label("Markeer", systemImage: summary.isFlagged ? "flag.fill" : "flag")
            }
            CategoryMenu(store: mail, message: summary)
            // Koude acquisitie volgens de agent: in één klik weg, zolang het in de inbox staat.
            if AgentCategory.isColdSales(flags: summary.flags), summary.mailbox == mail.inbox?.path,
               let junk = mail.mailbox(.junk)?.path {
                Button {
                    Task { await mail.apply(.move(junk), to: [summary]) }
                } label: {
                    Label("Naar Ongewenst", systemImage: "xmark.bin")
                }
                .help("Koude acquisitie: verplaats naar Ongewenst")
            }
            // Alleen bij een factuur ($MT_admin) die nog niet geboekt is.
            if AgentCategory.from(flags: summary.flags) == .admin && !AgentCategory.isBooked(flags: summary.flags) {
                Button {
                    Task {
                        await mail.setBooked([AdminItem(account: mail.accountID, mailbox: summary.mailbox, message: summary)], booked: true)
                    }
                } label: {
                    Label("Geboekt", systemImage: "checkmark.circle")
                }
            }
            // Dezelfde factuur, maar alleen als dit account een boekhoudadres heeft.
            if AgentCategory.from(flags: summary.flags) == .admin && !AgentCategory.isBooked(flags: summary.flags),
               !app.account.bookkeepingAddress.trimmingCharacters(in: .whitespaces).isEmpty {
                if mail.bookkeepingBusy.contains(summary.id) {
                    ProgressView()
                } else {
                    Button {
                        Task { await mail.sendToBookkeeping(summary) }
                    } label: {
                        Label("Naar boekhouding", systemImage: "tray.and.arrow.up")
                    }
                }
            }
            if mail.mailbox(.archive) != nil {
                Button {
                    Task { await mail.apply(.archive, to: [summary]) }
                } label: {
                    Label("Archiveer", systemImage: "archivebox")
                }
            }
            Button(role: .destructive) {
                Task { await mail.apply(.trash, to: [summary]) }
            } label: {
                Label("Verwijder", systemImage: "trash")
            }
        }
    }
}

/// Ingeklapte kaart voor een eerder bericht in een gesprek.
struct ThreadMessageCard: View {
    let message: MessageSummary
    let isExpanded: Bool
    let parsed: ParsedMessage?
    let onToggle: () -> Void

    var body: some View {
        Button(action: onToggle) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .top, spacing: 10) {
                    Avatar(address: message.from.first, size: 32)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(message.from.first?.displayName ?? "(onbekend)")
                            .font(.subheadline.weight(.semibold))
                        Text(message.date.formatted(date: .abbreviated, time: .shortened))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if !isExpanded, let preview = message.preview.map(PreviewText.clean), !preview.isEmpty {
                    Text(preview)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                if isExpanded {
                    if let parsed {
                        PlainTextBody(text: parsed.plainText ?? "")
                    } else {
                        ProgressView()
                            .frame(maxWidth: .infinity)
                    }
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.background.secondary, in: RoundedRectangle(cornerRadius: 14))
        }
        .buttonStyle(.plain)
        .padding(.horizontal)
    }
}

/// Platte tekst, met geciteerde stukken ingeklapt.
struct PlainTextBody: View {
    let text: String
    #if os(macOS)
    var find: MessageFind? = nil
    #endif
    @State private var showQuoted = false

    var parts: (own: String, quoted: String?) {
        let own = QuoteStripper.withoutQuotes(text)
        guard own != text.trimmingCharacters(in: .whitespacesAndNewlines), own.count < text.count else { return (text, nil) }
        let rest = String(text.dropFirst(own.count))
        return (own, rest.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    var body: some View {
        #if os(macOS)
        if let find, !find.query.isEmpty, find.count > 0 {
            searching(find)
        } else {
            normal
        }
        #else
        normal
        #endif
    }

    #if os(macOS)
    /// Tijdens zoeken: de hele tekst (ook het citaat) per alinea, treffers gekleurd.
    private func searching(_ find: MessageFind) -> some View {
        let all = MessageFind.ranges(of: find.query, in: text)
        return VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(MessageFind.paragraphs(text).enumerated()), id: \.offset) { i, para in
                Text(highlighted(para, matches: all, current: find.current))
                    .font(.body)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .id("mt-p\(i)")
            }
        }
    }

    private func highlighted(_ para: (text: String, range: Range<String.Index>), matches: [Range<String.Index>], current: Int) -> AttributedString {
        var a = AttributedString(para.text)
        for (k, r) in matches.enumerated() where para.range.contains(r.lowerBound) {
            let lo = text.distance(from: para.range.lowerBound, to: r.lowerBound)
            let hi = text.distance(from: para.range.lowerBound, to: min(r.upperBound, para.range.upperBound))
            let start = a.index(a.startIndex, offsetByCharacters: lo)
            let end = a.index(a.startIndex, offsetByCharacters: hi)
            a[start..<end].backgroundColor = k == current ? Color.orange : Color.yellow.opacity(0.6)
            if k == current { a[start..<end].foregroundColor = .black }
        }
        return a
    }
    #endif

    private var normal: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(linkified(parts.own))
                .font(.body)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
            if let quoted = parts.quoted, !quoted.isEmpty {
                Button {
                    withAnimation(.snappy) { showQuoted.toggle() }
                } label: {
                    Label(showQuoted ? "Verberg citaat" : "Toon citaat", systemImage: "ellipsis")
                        .font(.footnote)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                if showQuoted {
                    Text(quoted)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
            }
        }
    }

    func linkified(_ s: String) -> AttributedString {
        var a = AttributedString(s)
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else { return a }
        for m in detector.matches(in: s, range: NSRange(s.startIndex..., in: s)) {
            guard let url = m.url, let r = Range(m.range, in: s),
                  let lower = AttributedString.Index(r.lowerBound, within: a),
                  let upper = AttributedString.Index(r.upperBound, within: a) else { continue }
            a[lower..<upper].link = url
        }
        return a
    }
}

/// Uitnodiging in een mail: in één tik accepteren, met antwoord aan de organisator.
struct InviteCard: View {
    @Environment(AppModel.self) private var app
    let ics: String
    let message: ParsedMessage
    @State private var busy = false
    @State private var done: Attendee.Status?
    @State private var error: String?

    var event: CalendarEvent? { ICalendarDocument.events(from: ics).first }
    var isReply: Bool { ics.contains("METHOD:REPLY") }
    var isCancel: Bool { ics.contains("METHOD:CANCEL") }

    var body: some View {
        if let e = event {
            VStack(alignment: .leading, spacing: 10) {
                Label(isCancel ? "Afgezegd" : isReply ? "Antwoord op uitnodiging" : "Uitnodiging", systemImage: isCancel ? "calendar.badge.minus" : "calendar.badge.plus")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Text(e.summary).font(.headline)
                Text(e.isAllDay ? e.start.formatted(date: .complete, time: .omitted) : "\(e.start.formatted(date: .complete, time: .shortened)) – \(e.end.formatted(date: .omitted, time: .shortened))")
                    .font(.subheadline)
                if let loc = e.location { Text(loc).font(.subheadline).foregroundStyle(.secondary) }
                if !isReply && !isCancel {
                    if let done {
                        Label(label(done), systemImage: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                            .font(.subheadline.weight(.medium))
                    } else {
                        HStack {
                            Button("Accepteer") { respond(.accepted) }.buttonStyle(.borderedProminent)
                            Button("Misschien") { respond(.tentative) }.buttonStyle(.bordered)
                            Button("Weiger") { respond(.declined) }.buttonStyle(.bordered).tint(.red)
                        }
                        .disabled(busy)
                    }
                }
                if let error { Text(error).font(.footnote).foregroundStyle(.red) }
            }
            .padding()
            .frame(maxWidth: .infinity, alignment: .leading)
            .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 18))
            .padding(.horizontal)
        }
    }

    func label(_ s: Attendee.Status) -> String {
        switch s {
        case .accepted: return "Geaccepteerd en in je agenda gezet"
        case .tentative: return "Als 'misschien' in je agenda gezet"
        case .declined: return "Geweigerd"
        default: return "Beantwoord"
        }
    }

    func respond(_ status: Attendee.Status) {
        busy = true
        Task {
            defer { busy = false }
            do {
                if status != .declined, let cal = app.calendar.defaultCalendarID {
                    try await app.calendar.importInvite(ics, status: status, into: cal)
                }
                if let organizer = event?.organizer, let reply = ICalWriter.reply(to: ics, attendee: event.map(app.calendar.myAttendeeAddress(in:)) ?? app.account.email, name: app.account.displayName, status: status) {
                    let word = status == .accepted ? "Geaccepteerd" : status == .tentative ? "Voorlopig" : "Geweigerd"
                    var out = OutgoingMessage(from: app.account.fromAddress, to: [organizer], subject: "\(word): \(event?.summary ?? "")", body: "")
                    out.calendar = (method: "REPLY", ics: reply)
                    try await app.mail.send(out)
                }
                done = status
            } catch {
                self.error = MailStore.describe(error)
            }
        }
    }
}
