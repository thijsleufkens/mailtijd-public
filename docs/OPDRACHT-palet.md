# Opdracht: ⌘K-commandopalet, sneltoetsen, instellingen en Uitgaand

Lees eerst `docs/BRIEF-UI.md`. Lees dan `App/Shared/Model/AppModel.swift`,
`App/Shared/Model/MailStore.swift`, `App/Shared/Model/MailStore+Slim.swift`,
`App/Shared/Model/AccountSettings.swift`, `App/Shared/Views/RootView.swift`,
`App/Shared/Views/Mail/MailboxView.swift`, `App/Shared/Views/Settings/SettingsViews.swift`.

## 1. Nieuw: `App/Shared/Views/CommandPalette.swift`

`struct CommandPalette: View` zoals het ⌘K-venster van Notion/Linear: één zoekveld bovenaan
(autofocus via `@FocusState`), daaronder een lijst resultaten, pijltjes ↑/↓ kiezen
(`.onKeyPress(.upArrow)` / `.downArrow`), Enter voert uit (`.onSubmit` of `.onKeyPress(.return)`),
Esc sluit (`@Environment(\.dismiss)`). Resultaten zijn een `struct PaletteItem: Identifiable`
met `id`, `title`, `subtitle`, `icon` (SF Symbol) en `action: () -> Void`, in groepen:

- **Acties**: Nieuw bericht (`app.compose()`), Ga naar Vandaag / Agenda (`app.selection = .today / .agenda`),
  Alles verversen (`Task { await app.mail.refreshAll() }`).
- **Mappen**: elke `app.mail.mailboxes` waar `isSelectable` → `app.selection = .mailbox(box.path)`.
- **Berichten**: als de zoektekst ≥ 2 tekens is: de eerste 8 berichten uit
  `app.mail.list(inbox)` waarvan onderwerp of afzender de tekst bevat (hoofdletterongevoelig) →
  `app.selection = .mailbox(inbox)` en `app.openMessage = m.id` (zie 4).
- **Afspraken**: komende afspraken uit `app.calendar.occurrences` met de tekst in de titel (max 5)
  → `app.selection = .agenda`.

Filter Acties/Mappen ook op de tekst. Vormgeving: breedte 560, `.glassEffect` of
`.background(.regularMaterial)`, afgeronde hoeken 18, geselecteerde rij met
`Color.accentColor.opacity(0.15)` achtergrond, kleine groepskoppen in `.caption` grijs.

## 2. Wijzig `App/Shared/Model/AppModel.swift` (alleen toevoegen)

- `var showPalette = false`
- `var openMessage: MessageSummary.ID?` (verzoek om een bericht te openen; de view zet hem
  daarna weer op nil).
- Voeg niets anders toe.

## 3. Wijzig `App/Shared/Views/RootView.swift`

- Op het hoogste niveau (de view die PhoneRoot of SplitRoot kiest): `.sheet(isPresented:)` met
  `CommandPalette()` gebonden aan `app.showPalette`, en een verborgen knop met
  `.keyboardShortcut("k", modifiers: .command)` die `app.showPalette = true` zet
  (bijvoorbeeld in een `.background { Button("") {...}.keyboardShortcut(...).hidden() }`).
- In SplitRoot: `.onChange(of: app.openMessage)` → als niet nil: `selectedMessage = id`
  (via het bestaande `pendingOpen`-mechanisme als de map wisselt) en zet `app.openMessage = nil`.

## 4. Wijzig `App/Shared/Views/Mail/MailboxView.swift`: Gmail-sneltoetsen (macOS)

Binnen `#if os(macOS)`, met `.onKeyPress` op de lijst (alleen als er geen tekstveld focus heeft):
`j` volgende bericht, `k` vorige, `e` archiveren, `#` verwijderen, `r` beantwoorden,
`a` allen beantwoorden, `f` doorsturen, `s` markeren (vlag), `u` ongelezen,
`c` nieuw bericht, `/` zoekveld focussen, `h` snoozen tot de eerste `MailStore.snoozeOptions()`.
Gebruik de acties die MailboxView/MessageView al aanroepen (`mail.apply(...)`,
`app.reply`/`app.forward` hebben een `ParsedMessage` nodig: haal die met
`await app.mail.open(m)`). Voeg in het `.help`-menu niets toe.

## 5. Wijzig `App/Shared/Views/Settings/SettingsViews.swift`

Een sectie "Slimme functies": Toggle "Inbox splitsen in Belangrijk en Overig"
(`app.account.splitInbox`), Toggle "Gesprekken groeperen" (`app.account.conversations`),
Picker "Versturen ongedaan maken" met 0/5/10/20/30 seconden (`app.account.undoSendSeconds`),
en een lijst "Altijd naar…" met de `categoryOverrides` (adres + categorie, swipe/knop om te
verwijderen). Een NavigationLink "Uitgaand" naar `OutboxView` als `app.mail.outbox` niet leeg is.

## 6. Nieuw: `App/Shared/Views/Mail/OutboxView.swift`

Lijst van `app.mail.outbox` (ScheduledMail: onderwerp, aan, `sendAt` als datum+tijd), met
knop/swipe "Niet versturen" → `app.mail.unschedule(item)` (kijk naar de exacte signatuur).
Lege staat: `ContentUnavailableView("Niets ingepland", systemImage: "clock")`.

Behoud al het bestaande gedrag. Wijzig geen andere bestanden.
