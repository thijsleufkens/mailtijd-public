# Opdracht: gespreksweergave (zoals Gmail/Outlook, rustig als Notion)

Lees eerst `docs/BRIEF-UI.md`. Lees dan `Sources/MailtijdKit/Smart/Threads.swift`
(`MessageThread`: kijk naar de velden), `App/Shared/Model/MailStore+Slim.swift`
(`threads(in:category:)`), `App/Shared/Views/Mail/MailboxView.swift` en
`App/Shared/Views/Mail/MessageView.swift`.

## 1. Lijst (`MailboxView.swift`)

Als `app.account.conversations` true is en er niet gezocht wordt: toon per gesprek één rij
(gebruik `mail.threads(in: mailboxPath, category: …)` met dezelfde categorie-logica als nu).
De rij toont het nieuwste bericht zoals nu, plus: het aantal berichten als kleine grijze
capsule (`Text("\(n)")` met `.font(.caption2)`, `.padding(.horizontal, 6)`,
`.background(.quaternary, in: Capsule())`) als n > 1, en de namen van de deelnemers
(voornamen, komma-gescheiden, max 3) in plaats van alleen de afzender. Ongelezen als één bericht
in het gesprek ongelezen is. De selectie blijft het `MessageSummary.ID` van het nieuwste bericht,
zodat de rest van de app niet verandert. Acties (archiveren, verwijderen, snoozen, swipe) op een
gespreksrij gelden voor alle berichten in dat gesprek die in deze map staan.
Zonder de instelling: precies het huidige gedrag.

## 2. Lezer (`MessageView.swift`)

Als `app.account.conversations` true is en het geopende bericht in een gesprek met meer dan één
bericht zit (zoek het gesprek op via `app.mail.threads(in: summary.mailbox, category: nil)`):
toon boven het huidige bericht de eerdere berichten als ingeklapte kaarten (afzender, datum,
één regel `preview`), oudste bovenaan. Tikken op een kaart klapt hem uit: dan wordt de inhoud
geladen met `await app.mail.open(m)` en als platte tekst getoond (gebruik de bestaande
platte-tekstweergave in MessageView als die herbruikbaar is, anders `Text`). Het huidige
bericht blijft onderaan volledig zoals nu. Kaarten: `RoundedRectangle(cornerRadius: 14)`
met `.fill(.background.secondary)`, ruime padding, subtiele animatie (`withAnimation(.snappy)`).

Behoud al het bestaande gedrag. Wijzig alleen deze twee bestanden.
