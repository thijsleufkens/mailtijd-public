import SwiftUI
import MailtijdKit

// MARK: - Onboarding

/// Eerste start: accountgegevens en wachtwoorden invullen en testen.
struct OnboardingView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss

    @State private var mailPassword = ""
    @State private var calendarPassword = ""
    @State private var busy = false
    @State private var errorMessage: String?

    private var canConnect: Bool {
        !app.account.email.isEmpty && !mailPassword.isEmpty
    }

    var body: some View {
        @Bindable var app = app

        Form {
            Section {
                VStack(spacing: 12) {
                    Image(systemName: "envelope.badge")
                        .font(.system(size: 56))
                        .symbolRenderingMode(.hierarchical)
                        .foregroundStyle(Color.accentColor)
                    Text("Welkom bij Mailtijd")
                        .font(.title.bold())
                    Text("Je werkmail en werkagenda van Soverin, in één rustige app.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 16)
            }

            Section {
                TextField("Naam", text: $app.account.displayName).multilineTextAlignment(.leading)
                TextField("E-mailadres", text: $app.account.email).multilineTextAlignment(.leading)
                    .autocorrectionDisabled()
                    #if os(iOS)
                    .keyboardType(.emailAddress)
                    .textInputAutocapitalization(.never)
                    #endif
                SecureField("App-wachtwoord", text: $mailPassword)
            } header: {
                Text("Mail")
            } footer: {
                Text("Maak een app-wachtwoord aan op my.soverin.net onder Beveiliging. Mailtijd bewaart het alleen in de sleutelhanger van dit apparaat.")
            }

            Section {
                TextField("Suite-adres", text: $app.account.caldavURL,
                          prompt: Text("https://<naam>.suite.soverin.nl/remote.php/dav")).multilineTextAlignment(.leading)
                    .autocorrectionDisabled()
                    #if os(iOS)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    #endif
                TextField("LOGIN-code", text: $app.account.caldavUsername).multilineTextAlignment(.leading)
                    .autocorrectionDisabled()
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    #endif
                SecureField("App-wachtwoord agenda", text: $calendarPassword)
            } header: {
                Text("Agenda")
            } footer: {
                Text("Te vinden in Soverin Suite onder Instellingen → Beveiliging → Apparaten en sessies.")
            }

            Section("Geavanceerd") {
                DisclosureGroup("Servers") {
                    TextField("IMAP-server", text: $app.account.imapHost).multilineTextAlignment(.leading)
                        .autocorrectionDisabled()
                        #if os(iOS)
                        .textInputAutocapitalization(.never)
                        #endif
                    TextField("Poort", value: $app.account.imapPort, format: .number).multilineTextAlignment(.leading)
                    TextField("SMTP-server", text: $app.account.smtpHost).multilineTextAlignment(.leading)
                        .autocorrectionDisabled()
                        #if os(iOS)
                        .textInputAutocapitalization(.never)
                        #endif
                    TextField("Poort", value: $app.account.smtpPort, format: .number).multilineTextAlignment(.leading)
                }
            }

            Section {
                Button {
                    Task { await connect() }
                } label: {
                    if busy {
                        ProgressView()
                            .frame(maxWidth: .infinity)
                    } else {
                        Text("Verbind")
                            .frame(maxWidth: .infinity)
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(busy || !canConnect)

                if let errorMessage {
                    Text(errorMessage)
                        .font(.footnote)
                        .foregroundStyle(.red)
                }
            }
        }
        .formStyle(.grouped)
        .leadingFields()
    }

    private func connect() async {
        busy = true
        errorMessage = nil
        defer { busy = false }
        do {
            if !mailPassword.isEmpty {
                Keychain.setPassword(mailPassword, for: .mail, account: app.account.id)
            }
            if !calendarPassword.isEmpty {
                Keychain.setPassword(calendarPassword, for: .calendar, account: app.account.id)
            }
            let client = try await IMAPClient.connect(endpoint: app.account.imapEndpoint,
                credentials: MailCredentials(username: app.account.login, password: mailPassword),
                connector: NetworkConnector())
            await client.logout()
            await app.applyNewSettings()
            dismiss()
        } catch {
            errorMessage = MailStore.describe(error)
        }
    }
}

// MARK: - Instellingen

struct SettingsView: View {
    @Environment(AppModel.self) private var app

    /// Welk account de editor toont; `.new` = account toevoegen.
    enum EditorTarget: Identifiable {
        case new, edit(AccountSettings)
        var id: String { if case .edit(let a) = self { return a.id }; return "nieuw" }
        var account: AccountSettings? { if case .edit(let a) = self { return a }; return nil }
    }
    @State private var editor: EditorTarget?
    @State private var deletingAccount: AccountSettings?
    @State private var showingLogoutConfirmation = false

    var body: some View {
        #if os(macOS)
        // De Settings-scene heeft geen navigatiestack; zonder deze werkt de
        // NavigationLink naar Uitgaand niet.
        NavigationStack {
            form
                .navigationTitle("Instellingen")
        }
        #else
        form
        #endif
    }

    private var form: some View {
        @Bindable var app = app

        return Form {
            // 1. Accounts
            Section {
                ForEach(Profile.allCases) { profile in
                    Text(profile.title)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    ForEach(app.accounts(in: profile)) { account in
                        HStack {
                            Button {
                                editor = .edit(account)
                            } label: {
                                HStack {
                                    Text(account.title)
                                    Spacer()
                                    Text(account.email)
                                        .foregroundStyle(.secondary)
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            if account.id != AccountSettings.firstID {
                                Button(role: .destructive) {
                                    deletingAccount = account
                                } label: {
                                    Image(systemName: "trash")
                                }
                                .buttonStyle(.borderless)
                                .accessibilityLabel("Verwijder \(account.title)")
                            }
                        }
                    }
                }
                Button("Account toevoegen") {
                    editor = .new
                }
            } header: {
                Text("Accounts")
            }

            Section {
                Picker("Instellingen voor", selection: $app.activeAccountID) {
                    ForEach(app.accounts) { account in
                        Text(account.title).tag(account.id)
                    }
                }
            } footer: {
                Text("De instellingen hieronder gelden voor dit account.")
            }

            Section {
                ForEach(app.account.otherAddresses.indices, id: \.self) { i in
                    HStack {
                        TextField("oud@adres.nl", text: $app.account.otherAddresses[i]).multilineTextAlignment(.leading)
                            .labelsHidden()
                        Button { app.account.otherAddresses.remove(at: i) } label: { Image(systemName: "minus.circle") }
                            .buttonStyle(.borderless)
                            .accessibilityLabel("Verwijder adres")
                    }
                }
                Button("Voeg adres toe") { app.account.otherAddresses.append("") }
            } header: {
                Text("Andere adressen van mij")
            } footer: {
                Text("Mail aan deze adressen komt ook bij jou binnen. Mailtijd herkent ze als jij (niet in Cc bij Allen beantwoorden, uitnodigingen beantwoorden), maar verstuurt altijd vanaf \(app.account.email).")
            }

            // 2. Handtekening
            Section {
                TextField("Handtekening", text: $app.account.signature, axis: .vertical).multilineTextAlignment(.leading)
                    .lineLimit(3...8)
            } header: {
                Text("Handtekening")
            } footer: {
                Text("Links worden vanzelf klikbaar: www.…, https://…, e-mailadressen, en [tekst](https://…).")
            }

            Section {
                ForEach($app.account.meetingProviders) { $p in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            TextField("Naam", text: $p.name).labelsHidden().multilineTextAlignment(.leading)
                            Picker("Soort", selection: $p.kind) {
                                ForEach(MeetingProvider.Kind.allCases, id: \.self) { Text($0.label).tag($0) }
                            }
                            .labelsHidden()
                            .fixedSize()
                            if app.account.meetingProviders.first?.id == p.id {
                                Text("Standaard").font(.caption).foregroundStyle(.secondary)
                            } else {
                                Button("Maak standaard") {
                                    if let i = app.account.meetingProviders.firstIndex(where: { $0.id == p.id }) {
                                        let item = app.account.meetingProviders.remove(at: i)
                                        app.account.meetingProviders.insert(item, at: 0)
                                    }
                                }
                                .buttonStyle(.borderless)
                                .font(.caption)
                            }
                            Button {
                                app.account.meetingProviders.removeAll { $0.id == p.id }
                            } label: { Image(systemName: "minus.circle") }
                                .buttonStyle(.borderless)
                                .accessibilityLabel("Verwijder \(p.name)")
                        }
                        if p.kind == .jitsi {
                            TextField("Server", text: $p.url, prompt: Text("https://meet.jit.si")).multilineTextAlignment(.leading)
                        } else if p.kind == .fixed {
                            TextField("Link", text: $p.url, prompt: Text("https://teams.microsoft.com/l/meetup-join/…")).multilineTextAlignment(.leading)
                        }
                    }
                }
                Button("Voeg dienst toe") {
                    app.account.meetingProviders.append(MeetingProvider(name: "Teams", kind: .fixed))
                }
            } header: {
                Text("Vergaderlinks")
            } footer: {
                Text("Soverin Talk maakt per afspraak een nieuw gesprek aan. Jitsi maakt een nieuwe kamer op de server die je kiest. Een vaste link (bv. je Teams-vergaderruimte) wordt elke keer hergebruikt.")
            }

            Section {
                Link(destination: URL(string: "https://my.soverin.net")!) {
                    Label("Afwezigheidsbericht instellen bij Soverin", systemImage: "airplane.departure")
                }
            } header: {
                Text("Afwezigheid")
            } footer: {
                Text("Soverin biedt geen koppeling om dit vanuit een app te doen (geen ManageSieve). Je stelt het in op my.soverin.net; het werkt dan ook als Mailtijd dicht is.")
            }

            // 3. Agenda's
            Section("Agenda's") {
                ForEach(app.calendar.calendars) { calendar in
                    Toggle(isOn: Binding(
                        get: { !app.account.hiddenCalendars.contains(calendar.id) },
                        set: { isVisible in
                            if isVisible {
                                app.account.hiddenCalendars.remove(calendar.id)
                            } else {
                                _ = app.account.hiddenCalendars.insert(calendar.id)
                            }
                            Task { await app.calendar.load(force: true) }
                        }
                    )) {
                        HStack {
                            if let color = Color(hex: calendar.colorHex) {
                                Circle()
                                    .fill(color)
                                    .frame(width: 10, height: 10)
                            }
                            Text(calendar.name)
                        }
                    }
                }
                if app.calendar.calendars.isEmpty {
                    Text("Nog geen agenda's gevonden.")
                        .foregroundStyle(.secondary)
                    Button("Zoek opnieuw") {
                        Task { await app.calendar.load(force: true) }
                    }
                }
            }

            // 4. Meldingen
            Section {
                Toggle("Melding bij nieuwe mail", isOn: $app.account.notifyNewMail)
                Toggle("Herinnering 10 min voor afspraken", isOn: $app.account.eventReminders)
            } header: {
                Text("Meldingen")
            } footer: {
                Text("Staat je werkagenda ook in Apple Agenda? Dan krijg je herinneringen dubbel; laat deze dan uit.")
            }

            // 5. Slimme functies
            Section("Slimme functies") {
                Toggle("Gesprekken groeperen", isOn: $app.account.conversations)
                Picker("Versturen ongedaan maken", selection: $app.account.undoSendSeconds) {
                    ForEach([0, 5, 8, 10, 20, 30], id: \.self) { seconds in
                        Text(seconds == 0 ? "Direct" : "\(seconds) seconden").tag(seconds)
                    }
                }
                if !overrides.isEmpty {
                    Text("Belangrijk in Vandaag")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    ForEach(overrides) { row in
                        HStack {
                            Text(row.address)
                                .lineLimit(1)
                            Spacer()
                            Text(row.category == .important ? "Altijd" : "Nooit")
                                .foregroundStyle(.secondary)
                            Button(role: .destructive) {
                                app.account.categoryOverrides.removeValue(forKey: row.address)
                            } label: {
                                Image(systemName: "trash")
                            }
                            .buttonStyle(.borderless)
                            .accessibilityLabel("Verwijder regel voor \(row.address)")
                        }
                    }
                    .onDelete { indexes in
                        for index in indexes {
                            app.account.categoryOverrides.removeValue(forKey: overrides[index].address)
                        }
                    }
                }
            }

            if !app.mail.outbox.isEmpty {
                Section {
                    NavigationLink {
                        OutboxView()
                    } label: {
                        HStack {
                            Label("Uitgaand", systemImage: "paperplane")
                            Spacer()
                            Text("\(app.mail.outbox.count)")
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }

            // 6. Privacy
            Section("Privacy") {
                Label("Geen eigen server: Mailtijd praat alleen met Soverin.", systemImage: "server.rack")
                Label("Geen analytics of tracking.", systemImage: "chart.bar.xaxis")
                Label("Externe afbeeldingen standaard geblokkeerd.", systemImage: "photo.badge.exclamationmark")
                Label("Wachtwoorden alleen in de sleutelhanger van dit apparaat.", systemImage: "key.fill")

            }

            if !app.account.loadRemoteImagesFrom.isEmpty {
                Section("Afbeeldingen laden van") {
                    let allowedDomains = app.account.loadRemoteImagesFrom.sorted()
                    ForEach(allowedDomains, id: \.self) { domain in
                        Text(domain)
                    }
                    .onDelete { indexes in
                        for index in indexes {
                            app.account.loadRemoteImagesFrom.remove(allowedDomains[index])
                        }
                    }
                }
            }

            // 7. Afmelden
            Section {
                Button("Afmelden en lokale gegevens wissen", role: .destructive) {
                    showingLogoutConfirmation = true
                }
                .foregroundStyle(.red)
                .frame(maxWidth: .infinity)
            }
        }
        .formStyle(.grouped)
        .leadingFields()
        #if os(macOS)
        .frame(minWidth: 480, minHeight: 520)
        #endif
        .sheet(item: $editor) { target in
            AccountEditor(existing: target.account, profile: app.profile)
                .environment(app)
        }
        .confirmationDialog(
            "Afmelden en lokale gegevens wissen?",
            isPresented: $showingLogoutConfirmation,
            titleVisibility: .visible
        ) {
            Button("Afmelden en wissen", role: .destructive) {
                Keychain.setPassword("", for: .mail, account: app.account.id)
                Keychain.setPassword("", for: .calendar, account: app.account.id)
                var fresh = AccountSettings()
                fresh.id = app.account.id
                fresh.profile = app.account.profile
                app.account = fresh
                Task { await app.mail.reset() }
            }
            Button("Annuleren", role: .cancel) {}
        }
        .confirmationDialog(
            "Account \(deletingAccount?.title ?? "") verwijderen?",
            isPresented: Binding(
                get: { deletingAccount != nil },
                set: { if !$0 { deletingAccount = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("Verwijder", role: .destructive) {
                if let account = deletingAccount {
                    Task { await app.removeAccount(account.id) }
                }
                deletingAccount = nil
            }
            Button("Annuleren", role: .cancel) {
                deletingAccount = nil
            }
        } message: {
            Text("De mail blijft op de server staan; alleen Mailtijd vergeet het.")
        }
    }

    /// "Altijd naar…"-regels, gesorteerd op adres.
    private var overrides: [CategoryOverrideRow] {
        app.account.categoryOverrides
            .map { CategoryOverrideRow(address: $0.key, category: $0.value) }
            .sorted { $0.address < $1.address }
    }

    private struct CategoryOverrideRow: Identifiable {
        let address: String
        let category: InboxCategory
        var id: String { address }
    }
}
