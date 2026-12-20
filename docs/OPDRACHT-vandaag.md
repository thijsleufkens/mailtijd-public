# Opdracht: Vandaag-scherm en een slimmere inbox (stijl Things / Notion)

Lees eerst `docs/BRIEF-UI.md` (regels, API's, je kunt niet compileren). Lees daarna
`App/Shared/Model/MailStore.swift`, `App/Shared/Model/MailStore+Slim.swift`,
`App/Shared/Views/Mail/MailboxView.swift`, `App/Shared/Views/Components.swift` en
`Sources/MailtijdKit/Smart/Threads.swift` (`InboxCategory`: `.important`/`.other`, `MessageThread`).

## 1. Nieuw bestand `App/Shared/Views/Today/TodayView.swift`

`struct TodayView: View` met `@Environment(AppModel.self) private var app`. Een rustig overzicht
zoals "Vandaag" in Things: grote titel "Vandaag" met de datum eronder (`Fmt.dayHeader`), daarna
secties als lichte kaarten (`.glassEffect(.regular, in: RoundedRectangle(cornerRadius: 18))`),
alleen getoond als ze inhoud hebben:

1. **Agenda**: `app.calendar.occurrences(on: Date())`, tijd links (`Fmt.timeRange`), titel, locatie
   klein grijs; voorbije afspraken met `.opacity(0.45)`. Bovenaan `NextMeetingCard` als die bestaat
   (kijk in Components.swift naar de init).
2. **Terug uit snooze**: berichten uit `app.mail.list(inboxNaam)` waarvan `messageID` in
   `app.mail.returnedFromSnooze` zit. Icoon `alarm`.
3. **Belangrijk en ongelezen**: `app.mail.messages(in: inboxNaam, category: .important)` gefilterd
   op ongelezen (kijk in MessageSummary welk veld dat is), max 8.
4. **Opvolgen**: gemarkeerde berichten (flagged) uit de inbox, max 8.

`inboxNaam` = `app.mail.inbox?.name ?? "INBOX"`. Een berichtrij is compact: `Avatar`, afzender
vet, onderwerp, `Fmt.relative` rechts. Tikken opent het bericht: zet `app.selection =
.mailbox(inboxNaam)` en roep een closure `onOpen: (MessageSummary) -> Void` aan die als
init-parameter binnenkomt (default `{ _ in }`).

Lege staat (alles leeg): grote SF Symbol `sun.max`, "Niets dringends vandaag", subtekst
"Geniet ervan." — vriendelijk, gecentreerd.

## 2. Nieuw bestand `App/Shared/Views/Mail/SnoozeMenu.swift`

`struct SnoozeMenu: View` met `let items: [MessageSummary]`. Een `Menu` met label
`Label("Snooze", systemImage: "clock")` en per optie uit `app.mail.snoozeOptions()` (kijk naar
de exacte signatuur en het teruggegeven type) een knop die
`Task { await app.mail.snooze(items, until: datum) }` doet. Toon per optie de naam en de tijd
klein (`datum.formatted(.dateTime.weekday(.abbreviated).hour().minute())`).
Plus een `DatePicker`-optie is NIET nodig.

## 3. Wijzig `App/Shared/Views/Mail/MailboxView.swift`

- Als de getoonde map de inbox is en `app.account.splitInbox` true is: bovenaan een
  `Picker` met `.pickerStyle(.segmented)` "Belangrijk" / "Overig" (state
  `@State private var category: InboxCategory = .important`), met in het label het aantal
  ongelezen (`app.mail.unreadCount(in:category:)`) als dat > 0. De lijst gebruikt dan
  `app.mail.messages(in:category:)`; anders de bestaande lijst.
- Contextmenu van een rij krijgt: `SnoozeMenu(items: [m])`, en (alleen inbox + splitInbox)
  "Altijd naar Overig" / "Altijd naar Belangrijk": zet
  `app.account.categoryOverrides[afzenderadres.lowercased()] = .other/.important`
  (afzenderadres: kijk in MessageSummary hoe de afzender heet).
- Swipe naar links op iOS: voeg een oranje `clock`-swipe toe die snoozet tot de eerste optie
  van `snoozeOptions()` ("Later vandaag" of wat er als eerste komt).
- Lege lijst in de inbox: `ContentUnavailableView` met `checkmark.circle`, "Inbox leeg",
  "Alles is afgehandeld. Tijd voor koffie." (zoals Things' lege Vandaag).

Behoud al het bestaande gedrag. Wijzig geen andere bestanden en geen model-code.
