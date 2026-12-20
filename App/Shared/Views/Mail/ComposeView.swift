import SwiftUI
import UniformTypeIdentifiers
import MailtijdKit

struct ComposeView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    #if os(macOS)
    @Environment(\.dismissWindow) private var dismissWindow
    @State private var closeGuard = WindowCloseGuard()
    #endif
    @State var context: ComposeContext
    @State private var toText = ""
    @State private var ccText = ""
    @State private var bccText = ""
    @State private var showCc = false
    @State private var sending = false
    @State private var error: String?
    @State private var importing = false
    @State private var confirmDiscard = false
    @State private var importingImage = false
    @State private var available: CGFloat = 700
    @State private var editor = RichEditorController()
    private let initialHTML: String
    @FocusState private var focus: Field?

    enum Field { case to, cc, bcc, subject, body }

    init(context: ComposeContext) {
        _context = State(initialValue: context)
        initialHTML = context.html ?? HTMLCompose.fromPlain(context.body)
        _toText = State(initialValue: context.to.map(\.headerValue).joined(separator: ", "))
        _ccText = State(initialValue: context.cc.map(\.headerValue).joined(separator: ", "))
        _bccText = State(initialValue: context.bcc.map(\.headerValue).joined(separator: ", "))
        _showCc = State(initialValue: !context.cc.isEmpty || !context.bcc.isEmpty)
    }

    var suggestions: [EmailAddress] {
        let field: String
        switch focus {
        case .to: field = toText
        case .cc: field = ccText
        case .bcc: field = bccText
        default: return []
        }
        let last = field.split(separator: ",").last.map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
        let already = AddressParser.parseList(toText + "," + ccText + "," + bccText).map(\.address)
        return app.addressSuggestions(for: last, excluding: already, limit: 5)
    }

    /// Bestanden inlezen als bijlage; wat niet lukt meldt hij, in plaats van het stil over te slaan.
    private func attach(_ urls: [URL]) {
        var failed: [String] = []
        for url in urls {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            guard let data = try? Data(contentsOf: url) else {
                failed.append(url.lastPathComponent)
                continue
            }
            let type = UTType(filenameExtension: url.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
            context.attachments.append(ComposeAttachment(filename: url.lastPathComponent, mimeType: type, data: Array(data)))
        }
        error = failed.isEmpty ? nil : "Kon niet lezen: \(failed.joined(separator: ", "))"
    }

    /// Het account waarvan dit bericht vertrekt.
    var fromAccount: AccountSettings {
        app.accounts.first { $0.id == context.accountID } ?? app.account
    }
    var fromStore: MailStore { app.store(fromAccount.id) }

    var canSend: Bool {
        !AddressParser.parseList(toText + "," + ccText + "," + bccText).isEmpty && !sending
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                AdaptiveForm {
                    Section {
                        if app.profileAccounts.count > 1 {
                            Picker("Van", selection: Binding(get: { fromAccount.id }, set: { context.accountID = $0 })) {
                                ForEach(app.profileAccounts) { a in
                                    Text("\(a.title) <\(a.email)>").tag(a.id)
                                }
                            }
                        }
                        addressField("Aan", text: $toText, field: .to)
                        if showCc {
                            addressField("Cc", text: $ccText, field: .cc)
                            addressField("Bcc", text: $bccText, field: .bcc)
                        }
                        HStack {
                            TextField("Onderwerp", text: $context.subject).formTextField()
                                .focused($focus, equals: .subject)
                                .font(.headline)
                            if !showCc {
                                Button("Cc/Bcc") { withAnimation { showCc = true } }
                                    .font(.footnote)
                                    .buttonStyle(.borderless)
                            }
                        }
                    }
                    if !suggestions.isEmpty {
                        Section("Suggesties") {
                            ForEach(suggestions, id: \.address) { s in
                                Button {
                                    accept(s)
                                } label: {
                                    HStack {
                                        Avatar(address: s, size: 28)
                                        VStack(alignment: .leading) {
                                            Text(s.displayName)
                                            Text(s.address).font(.caption).foregroundStyle(.secondary)
                                        }
                                    }
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    Section(context.attachments.isEmpty ? "" : "Bijlagen") {
                        ForEach(context.attachments) { a in
                            HStack {
                                Image(systemName: "paperclip")
                                Text(a.filename).lineLimit(1)
                                Spacer()
                                Text(Fmt.size(a.data.count)).foregroundStyle(.secondary).font(.caption)
                                Button {
                                    context.attachments.removeAll { $0.id == a.id }
                                } label: {
                                    Image(systemName: "xmark.circle.fill")
                                }
                                .buttonStyle(.borderless)
                                .accessibilityLabel("Verwijder \(a.filename)")
                            }
                        }
                        Button {
                            importing = true
                        } label: {
                            Label("Voeg bijlage toe…", systemImage: "paperclip")
                        }
                        .buttonStyle(.borderless)
                    }
                    Section {
                        RichEditorToolbar(controller: editor) { importingImage = true }
                        RichEditor(initialHTML: initialHTML, controller: editor)
                            .frame(minHeight: max(300, available - 300))
                            .onChange(of: editor.html) { _, html in context.body = HTMLText.toPlain(html) }
                    }
                    if let error {
                        Section {
                            Label(error, systemImage: "exclamationmark.triangle.fill")
                                .foregroundStyle(.red)
                        }
                    }
                }
                .formStyle(.grouped)
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { available = $0 }
            .navigationTitle(context.subject.isEmpty ? "Nieuw bericht" : context.subject)
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Annuleer") {
                        if hasContent { confirmDiscard = true } else { close() }
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Menu {
                        Section("Later versturen") {
                            ForEach(laterOptions, id: \.label) { option in
                                Button(option.label) { sendLater(option.date) }
                            }
                        }
                    } label: {
                        Label("Verstuur", systemImage: "paperplane.fill")
                    } primaryAction: {
                        send()
                    }
                    .disabled(!canSend)
                    .keyboardShortcut(.return, modifiers: .command)
                }
            }
            .fileImporter(isPresented: $importing, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
                switch result {
                case .success(let urls): attach(urls)
                case .failure(let e): error = "Bijlage toevoegen lukte niet: \(e.localizedDescription)"
                }
            }
            #if os(macOS)
            .dropDestination(for: URL.self) { urls, _ in
                let files = urls.filter(\.isFileURL)
                attach(files)
                return !files.isEmpty
            }
            #endif
            .background {
                // Tweede bestandskiezer, alleen voor plaatjes in de tekst.
                Color.clear.fileImporter(isPresented: $importingImage, allowedContentTypes: [.image], allowsMultipleSelection: true) { result in
                    guard case .success(let urls) = result else { return }
                    for url in urls {
                        let scoped = url.startAccessingSecurityScopedResource()
                        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                        guard let data = try? Data(contentsOf: url) else { continue }
                        let type = UTType(filenameExtension: url.pathExtension)?.preferredMIMEType ?? "image/png"
                        editor.insertImage(data: data, mimeType: type)
                    }
                }
            }
            .confirmationDialog("Bericht weggooien?", isPresented: $confirmDiscard) {
                Button("Bewaar als concept") {
                    Task {
                        try? await fromStore.saveDraft(outgoing())
                        close()
                    }
                }
                Button("Gooi weg", role: .destructive) { close() }
                Button("Blijf schrijven", role: .cancel) {}
            }
            #if os(macOS)
            .background(WindowAccessor { window in
                closeGuard.attach(to: window) { hasContent ? { confirmDiscard = true; return false }() : true }
            })
            #endif
            .onAppear {
                if context.to.isEmpty { focus = .to } else { DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { editor.focus() } }
                if context.body.isEmpty && !app.signature(for: fromAccount.id).isEmpty { context.body = app.signature(for: fromAccount.id) }
            }
        }
        #if os(macOS)
        .frame(minWidth: 560, minHeight: 520)
        #endif
    }

    var laterOptions: [(label: String, date: Date)] {
        let cal = Calendar.current
        let now = Date()
        func at(_ d: Date, _ h: Int) -> Date { cal.date(bySettingHour: h, minute: 0, second: 0, of: d) ?? d }
        let tomorrow = cal.date(byAdding: .day, value: 1, to: now)!
        var out: [(String, Date)] = [("Morgen 08:00", at(tomorrow, 8)), ("Morgen 13:00", at(tomorrow, 13))]
        let weekday = cal.component(.weekday, from: now)
        let toMon = (9 - weekday) % 7 == 0 ? 7 : (9 - weekday) % 7
        out.append(("Maandag 08:00", at(cal.date(byAdding: .day, value: toMon, to: now)!, 8)))
        return out
    }

    func addressField(_ label: String, text: Binding<String>, field: Field) -> some View {
        HStack {
            Text(label)
                .foregroundStyle(.secondary)
                .frame(width: 40, alignment: .leading)
            TextField("", text: text, prompt: Text("naam@voorbeeld.nl")).formTextField()
                .focused($focus, equals: field)
                .textContentType(.emailAddress)
                .autocorrectionDisabled()
                #if os(iOS)
                .textInputAutocapitalization(.never)
                .keyboardType(.emailAddress)
                #endif
        }
    }

    func accept(_ s: EmailAddress) {
        func replaceLast(_ t: String) -> String {
            var parts = t.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
            if !parts.isEmpty { parts.removeLast() }
            parts.append(s.headerValue)
            return parts.joined(separator: ", ") + ", "
        }
        switch focus {
        case .cc: ccText = replaceLast(ccText)
        case .bcc: bccText = replaceLast(bccText)
        default: toText = replaceLast(toText)
        }
    }

    func outgoing() -> OutgoingMessage {
        let domain = fromAccount.email.split(separator: "@").last.map(String.init) ?? "mailtijd.local"
        let (html, images) = HTMLCompose.extractInlineImages(editor.html, domain: domain)
        var m = OutgoingMessage(
            from: fromAccount.fromAddress,
            to: AddressParser.parseList(EncodedWord.decode(toText)),
            cc: AddressParser.parseList(EncodedWord.decode(ccText)),
            bcc: AddressParser.parseList(EncodedWord.decode(bccText)),
            subject: context.subject,
            body: context.body,
            inReplyTo: context.inReplyTo,
            references: context.references,
            attachments: context.attachments.map { (filename: $0.filename, mimeType: $0.mimeType, data: $0.data) }
        )
        m.html = HTMLCompose.document(body: html)
        m.inlineImages = images.map { (contentID: $0.contentID, mimeType: $0.mimeType, data: $0.data) }
        m.body = HTMLText.toPlain(html)
        return m
    }

    /// Huidige invoer als context, om terug te kunnen keren na "ongedaan maken".
    func currentContext() -> ComposeContext {
        var c = context
        let o = outgoing()
        c.to = o.to
        c.cc = o.cc
        c.bcc = o.bcc
        return c
    }

    /// Is er iets dat verloren gaat bij sluiten?
    var hasContent: Bool {
        let body = context.body.trimmingCharacters(in: .whitespacesAndNewlines).count
        let sig = app.signature(for: fromAccount.id).trimmingCharacters(in: .whitespacesAndNewlines).count
        return body > sig + 5 || !context.subject.isEmpty || !context.attachments.isEmpty
            || !toText.trimmingCharacters(in: .whitespaces).isEmpty
    }

    /// Sluit het opstelvenster (Mac) of het blad (iPhone/iPad).
    func close() {
        #if os(macOS)
        if closeGuard.window != nil { closeGuard.closeNow() } else { dismissWindow(id: "compose", value: context.id) }
        #else
        dismiss()
        #endif
    }

    func send() {
        error = nil
        fromStore.queueSend(outgoing(), context: currentContext())
        close()
    }

    func sendLater(_ date: Date) {
        fromStore.schedule(outgoing(), at: date)
        close()
    }
}
