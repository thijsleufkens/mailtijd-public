import SwiftUI
import MailtijdKit

/// Sheet om een account toe te voegen of te wijzigen. "Verbind" test eerst de
/// IMAP-login; pas als die lukt worden de gegevens en wachtwoorden bewaard.
struct AccountEditor: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss

    /// Het account dat bewerkt wordt; nil = nieuw account.
    let existing: AccountSettings?

    @State private var settings: AccountSettings
    @State private var provider: Provider
    @State private var mailPassword = ""
    @State private var calendarPassword = ""
    @State private var busy = false
    @State private var errorMessage: String?

    init(existing: AccountSettings?, profile: Profile) {
        self.existing = existing
        var s = existing ?? AccountSettings()
        if existing == nil {
            s.profile = profile
            // Een nieuw account begint zonder agenda.
            s.caldavURL = ""
            s.caldavUsername = ""
        }
        _settings = State(initialValue: s)
        _provider = State(initialValue: Provider.matching(s))
    }

    private var isNew: Bool { existing == nil }

    private var canConnect: Bool {
        guard !settings.email.isEmpty else { return false }
        if !mailPassword.isEmpty { return true }
        guard let existing else { return false }
        // Leeg veld bij een bestaand account = het bewaarde wachtwoord.
        return Keychain.password(.mail, account: existing.id) != nil
    }

    var body: some View {
        NavigationStack {
            form
                .navigationTitle(isNew ? "Account toevoegen" : settings.title)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Annuleer") { dismiss() }
                    }
                }
        }
        .macSheetSize()
    }

    private var form: some View {
        Form {
            Section {
                Picker("Profiel", selection: $settings.profile) {
                    ForEach(Profile.allCases) { Text($0.title).tag($0) }
                }
                TextField("Naam in de zijbalk", text: $settings.name)
                    .formRow("Naam in de zijbalk")
                TextField("Je naam", text: $settings.displayName)
                    .formRow("Je naam")
                TextField("E-mailadres", text: $settings.email)
                    .formRow("E-mailadres")
                    .onChange(of: settings.email) { _, mail in
                        if AccountSettings.isGmailAddress(mail), provider != .gmail { provider = .gmail }
                    }
                    .onChange(of: settings.email) { _, mail in
                        if AccountSettings.isGmailAddress(mail), provider != .gmail { provider = .gmail }
                    }
                    .autocorrectionDisabled()
                    #if os(iOS)
                    .keyboardType(.emailAddress)
                    .textInputAutocapitalization(.never)
                    #endif
                SecureField(isNew ? "Wachtwoord" : "Wachtwoord (leeg = ongewijzigd)", text: $mailPassword)
                    .formRow(isNew ? "Wachtwoord" : "Wachtwoord (leeg = ongewijzigd)")
            } header: {
                Text(isNew ? "Nieuw account" : "Account")
            }

            Section {
                Picker("Provider", selection: $provider) {
                    ForEach(Provider.allCases) { Text($0.title).tag($0) }
                }
                .onChange(of: provider) { _, p in
                    var s = settings
                    p.apply(to: &s)
                    settings = s
                }
            } header: {
                Text("Snelkeuze provider")
            } footer: {
                if provider == .gmail {
                    Text("Gmail: maak een app-wachtwoord aan op myaccount.google.com/apppasswords (daarvoor moet verificatie in twee stappen aanstaan) en vul dat hierboven in. Je Google-agenda koppelt Mailtijd niet.")
                } else {
                    if provider == .gmail {
                    Text("Gmail: maak een app-wachtwoord aan op myaccount.google.com/apppasswords (daarvoor moet verificatie in twee stappen aanstaan) en vul dat hierboven in. Je Google-agenda koppelt Mailtijd niet.")
                } else {
                    Text("Vult de IMAP- en SMTP-servers hieronder in. Kies Anders om zelf servers op te geven.")
                }
                }
            }

            Section("Geavanceerd") {
                DisclosureGroup("Servers") {
                    TextField("IMAP-server", text: $settings.imapHost)
                        .formRow("IMAP-server")
                        .autocorrectionDisabled()
                        #if os(iOS)
                        .textInputAutocapitalization(.never)
                        #endif
                    TextField("Poort", value: $settings.imapPort, format: .number)
                        .formRow("Poort")
                    TextField("SMTP-server", text: $settings.smtpHost)
                        .formRow("SMTP-server")
                        .autocorrectionDisabled()
                        #if os(iOS)
                        .textInputAutocapitalization(.never)
                        #endif
                    TextField("Poort", value: $settings.smtpPort, format: .number)
                        .formRow("Poort")
                    TextField("Inlognaam (leeg = mailadres)", text: $settings.loginName)
                        .formRow("Inlognaam (leeg = mailadres)")
                        .autocorrectionDisabled()
                        #if os(iOS)
                        .textInputAutocapitalization(.never)
                        #endif
                }
            }

            Section {
                TextField("CalDAV-URL", text: $settings.caldavURL,
                          prompt: Text("https://<naam>.suite.soverin.nl/remote.php/dav"))
                    .formRow("CalDAV-URL")
                    .autocorrectionDisabled()
                    #if os(iOS)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    #endif
                TextField("Gebruikersnaam", text: $settings.caldavUsername)
                    .formRow("Gebruikersnaam")
                    .autocorrectionDisabled()
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    #endif
                SecureField(isNew ? "Wachtwoord agenda" : "Wachtwoord agenda (leeg = ongewijzigd)", text: $calendarPassword)
                    .formRow(isNew ? "Wachtwoord agenda" : "Wachtwoord agenda (leeg = ongewijzigd)")
            } header: {
                Text("Agenda (optioneel)")
            } footer: {
                Text("Laat leeg als je de agenda van dit account niet wilt zien.")
            }

            Section {
                TextField("Boekhouding (inbox-adres voor facturen)", text: $settings.bookkeepingAddress)
                    .formRow("Boekhouding")
                    .autocorrectionDisabled()
                    #if os(iOS)
                    .keyboardType(.emailAddress)
                    .textInputAutocapitalization(.never)
                    #endif
            } header: {
                Text("Boekhouding (optioneel)")
            } footer: {
                Text("Inbox-adres voor inkoopfacturen (bv. Digiboox). Met een adres verschijnt de knop \"Naar boekhouding\" bij openstaande facturen. Leeg = uit.")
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

    /// Test de IMAP-login en bewaar pas bij succes. Bij een nieuw account is het
    /// id pas na addAccount bekend, dus testen we met het ingevoerde wachtwoord.
    private func connect() async {
        busy = true
        errorMessage = nil
        defer { busy = false }

        let password: String
        if !mailPassword.isEmpty {
            password = mailPassword
        } else if let existing, let stored = Keychain.password(.mail, account: existing.id) {
            password = stored
        } else {
            errorMessage = "Vul een wachtwoord in."
            return
        }
        guard !settings.email.isEmpty else {
            errorMessage = "Vul een e-mailadres in."
            return
        }

        do {
            let client = try await IMAPClient.connect(
                endpoint: settings.imapEndpoint,
                credentials: MailCredentials(username: settings.login, password: password),
                connector: NetworkConnector())
            await client.logout()
        } catch {
            errorMessage = MailStore.describe(error)
            return
        }

        // Inloggen lukt: pas nu bewaren.
        let id: String
        if let existing {
            id = existing.id
            if let i = app.accounts.firstIndex(where: { $0.id == id }) {
                app.accounts[i] = settings
            }
        } else {
            id = app.addAccount(settings)
        }
        Keychain.setPassword(password, for: .mail, account: id)
        if !calendarPassword.isEmpty {
            Keychain.setPassword(calendarPassword, for: .calendar, account: id)
        }
        await app.applyNewSettings(for: id)
        dismiss()
    }

    /// Bekende providers voor de snelkeuze.
    private enum Provider: String, CaseIterable, Identifiable {
        case soverin, one, gmail, anders

        var id: String { rawValue }
        var title: String {
            switch self {
            case .soverin: return "Soverin"
            case .one: return "one.com"
            case .gmail: return "Gmail"
            case .gmail: return "Gmail"
            case .anders: return "Anders"
            }
        }

        static func matching(_ s: AccountSettings) -> Provider {
            if s.imapHost == "imap.soverin.net" { return .soverin }
            if s.imapHost == "imap.one.com" { return .one }
            if s.isGmail { return .gmail }
            return .anders
        }

        func apply(to s: inout AccountSettings) {
            switch self {
            case .soverin:
                s.imapHost = "imap.soverin.net"
                s.imapPort = 993
                s.smtpHost = "smtp.soverin.net"
                s.smtpPort = 465
            case .one:
                s.imapHost = "imap.one.com"
                s.imapPort = 993
                s.smtpHost = "send.one.com"
                s.smtpPort = 465
            case .gmail:
                s.useGmailServers()
            case .anders:
                break
            }
        }
    }
}
