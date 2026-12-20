# Opdracht: onboarding en instellingen

Lees eerst `docs/BRIEF-UI.md`. Maak precies dit bestand:
`App/Shared/Views/Settings/SettingsViews.swift` met twee views.

## `struct OnboardingView: View` (geen parameters)

Eerste start. Bovenaan groot een envelop+kalender-icoon (`Image(systemName: "envelope.badge")`,
`.font(.system(size: 56))`, `.symbolRenderingMode(.hierarchical)`), titel "Welkom bij Mailtijd",
ondertitel "Je werkmail en werkagenda van Soverin, in één rustige app."

Daaronder een `Form` met drie secties:
1. **Mail** — "Naam" (`app.account.displayName`), "E-mailadres" (`app.account.email`),
   "App-wachtwoord" (`SecureField`, lokale `@State var mailPassword`). Footer: "Maak een
   app-wachtwoord aan op my.soverin.net onder Beveiliging. Mailtijd bewaart het alleen in de
   sleutelhanger van dit apparaat."
2. **Agenda** — "Suite-adres" (`app.account.caldavURL`), "LOGIN-code" (`app.account.caldavUsername`),
   "App-wachtwoord agenda" (`SecureField`, `@State var calendarPassword`). Footer: "Te vinden in
   Soverin Suite onder Instellingen → Beveiliging → Apparaten en sessies."
3. **Geavanceerd** (in een `DisclosureGroup("Servers")`) — IMAP-server + poort, SMTP-server + poort
   (`TextField` met `value:` en `format: .number` voor poorten).

Knop "Verbind" (`.buttonStyle(.borderedProminent)`, volle breedte), uit als e-mail of
mailwachtwoord leeg is. Bij tikken: `busy = true`, wachtwoorden opslaan met
`Keychain.setPassword(_, for: .mail)` / `.calendar` (alleen als niet leeg), dan **testen**:
```swift
let client = try await IMAPClient.connect(endpoint: app.account.imapEndpoint,
    credentials: MailCredentials(username: app.account.email, password: mailPassword),
    connector: NetworkConnector())
await client.logout()
```
Lukt dat: `await app.applyNewSettings()`. Mislukt: foutmelding tonen met `MailStore.describe(error)`
in rood onder de knop. Tijdens `busy` een `ProgressView` in de knop.
Hint bovenaan het e-mailveld: als het e-mailadres eindigt op "@datawijs.nl" en caldavUsername leeg
is, niets automatisch doen (geen magie).

## `struct SettingsView: View` (geen parameters)

`Form` (op macOS `.formStyle(.grouped)` en `.frame(minWidth: 480, minHeight: 520)`):
1. **Account** — naam, e-mailadres (alleen-lezen `LabeledContent`), knop "Wijzig wachtwoorden en servers"
   die een sheet met `OnboardingView()` toont.
2. **Handtekening** — `TextField("Handtekening", text: $app.account.signature, axis: .vertical)`
   met `lineLimit(3...8)`. Let op: `app` komt uit `@Environment(AppModel.self)`; maak een
   `@Bindable var app = app` binnen `body` om `$app.account.signature` te kunnen gebruiken.
3. **Agenda's** — per `app.calendar.calendars` een `Toggle` met kleurbolletje (`Color(hex:)`) en naam;
   aan = niet in `app.account.hiddenCalendars` (Set<String> met `calendar.id`). Wijzigen van een toggle
   past de set aan en roept `Task { await app.calendar.load(force: true) }`.
   Lege lijst: tekst "Nog geen agenda's gevonden." + knop "Zoek opnieuw" → `await app.calendar.loadCalendars()`.
4. **Meldingen** — toggles "Melding bij nieuwe mail" (`notifyNewMail`) en
   "Herinnering 10 min voor afspraken" (`eventReminders`), footer: "Staat je werkagenda ook in
   Apple Agenda? Dan krijg je herinneringen dubbel; laat deze dan uit."
5. **Privacy** — vaste tekst, opsomming met `Label`s:
   "Geen eigen server: Mailtijd praat alleen met Soverin." / "Geen analytics of tracking." /
   "Externe afbeeldingen standaard geblokkeerd." / "Wachtwoorden alleen in de sleutelhanger van dit apparaat."
   Plus de lijst `app.account.loadRemoteImagesFrom` (domeinen waarvoor je afbeeldingen toestond)
   met `.onDelete` om er een weg te halen.
6. Onderaan rode knop "Afmelden en lokale gegevens wissen" met `confirmationDialog`; bevestigen:
   `Keychain.setPassword("", for: .mail)`, idem `.calendar`, `app.account = AccountSettings()`,
   `Task { await app.mail.reset() }`.
