# Opdracht: agenda-schermen

Lees eerst `docs/BRIEF-UI.md`. Maak precies deze drie bestanden:

## 1. `App/Shared/Views/Agenda/AgendaView.swift`

`struct AgendaView: View` (geen parameters). Bovenaan een **weekstrook**: 7 dagen (ma–zo) van de
week van `selectedDay`, elk een knop met afgekorte weekdag + dagnummer, geselecteerde dag
gevuld met accentkleur, vandaag in accentkleur-tekst, onder elke dag max 3 stipjes in de
agendakleuren van die dag. Pijltjes/vegen naar vorige/volgende week; knop "Vandaag".

Daaronder een `Picker` (segmented) met `Dag` en `Lijst`:
- **Dag**: `DayTimelineView(day: selectedDay)` (bestand 2).
- **Lijst**: `List` met secties per dag (koptekst `Fmt.dayHeader`) voor de 21 dagen vanaf
  `selectedDay`, rijen met gekleurd balkje (agendakleur via
  `Color(hex: app.calendar.calendar(o.calendarID)?.colorHex) ?? .accentColor`), titel, `Fmt.timeRange(o)`,
  locatie. Lege dagen overslaan. Leeg geheel: `ContentUnavailableView("Niets gepland", systemImage: "calendar")`.

Tik op een afspraak → `.sheet(item:)` met `EventDetailView(occurrence:)`. Toolbar: knop "+"
(`Label("Nieuwe afspraak", systemImage: "plus")`) opent `EventEditorView(occurrence: nil, day: selectedDay)`
in een sheet. `.task(id: selectedDay) { await app.calendar.load(around: selectedDay) }` en
`.refreshable { await app.calendar.load(around: selectedDay, force: true) }`.
`navigationTitle`: maand + jaar van `selectedDay` (bv. "december 2026", via `.formatted(.dateTime.month(.wide).year())`).
Toon `ErrorBanner` als `app.calendar.lastError` niet nil is (wegtikken zet hem op nil).

## 2. `App/Shared/Views/Agenda/DayTimelineView.swift`

`struct DayTimelineView: View { let day: Date }`. Bovenaan hele-dag-afspraken als kleine
gekleurde capsules. Daaronder een verticale `ScrollView` met een urenraster 0–24 (60 pt per
uur, uurlabels "08:00" links, dunne lijnen), afspraken als afgeronde blokken op de juiste
hoogte/positie, achtergrond agendakleur met opacity 0.18, linkerrand in de volle kleur,
titel + tijd. **Overlappende afspraken naast elkaar** in kolommen (simpel greedy algoritme:
sorteer op start, wijs elke afspraak de eerste kolom toe waarvan de laatste afspraak al
afgelopen is; breedte = totale breedte / aantal kolommen in die overlap-groep).
Als `day` vandaag is: een rode lijn op de huidige tijd (`TimelineView(.periodic(from: .now, by: 60))`).
Scroll bij verschijnen naar 07:00 (of naar het huidige uur als dat later is) met `ScrollViewReader`.
Tik op een blok → `EventDetailView` in een sheet (zelfde als AgendaView, eigen `@State`).
Afspraken die over middernacht lopen: knip af op de dag.

## 3. `App/Shared/Views/Agenda/EventViews.swift`

- `struct EventDetailView: View { let occurrence: EventOccurrence }`: in `NavigationStack`.
  Titel groot, datum + `Fmt.timeRange`, agendanaam met kleurbolletje, locatie, knop
  "Deelnemen" (`Link`) als `occurrence.event.conferenceURL` bestaat, notities (selecteerbaar),
  organisator en deelnemers met status-icoon (accepted ✓ groen, declined ✗ rood, tentative ? oranje,
  anders grijs). Als jij (`app.account.email`, hoofdletterongevoelig) deelnemer bent: drie knoppen
  Accepteer/Misschien/Weiger → `app.calendar.respond(occurrence, status:)`.
  Toolbar: "Wijzig" (opent `EventEditorView(occurrence: occurrence, day: occurrence.start)`) en
  "Verwijder" (rood). Bij een herhalende afspraak (`app.calendar.isRecurring(occurrence)`) vraagt
  verwijderen via `confirmationDialog`: "Alleen deze" / "Hele reeks". Agenda read-only → geen wijzig/verwijder.
- `struct EventEditorView: View { let occurrence: EventOccurrence?; let day: Date }`: `Form` met
  titel, locatie, toggle "Hele dag", `DatePicker` begin en eind (eind schuift mee als begin
  verschuift, zelfde duur), `Picker` herhaling (Nooit=nil, Elke dag="FREQ=DAILY", Elke werkdag=
  "FREQ=WEEKLY;BYDAY=MO,TU,WE,TH,FR", Elke week="FREQ=WEEKLY", Elke maand="FREQ=MONTHLY",
  Elk jaar="FREQ=YEARLY"), `Picker` melding (Geen, 5, 10, 15, 30, 60 min vooraf), `Picker` agenda
  (alleen `visibleCalendars` die niet readOnly zijn; alleen bij nieuw), notities (`TextField(axis: .vertical)`).
  Nieuw: start = `day` op het eerstvolgende hele uur (als day vandaag is), anders 09:00; duur 1 uur.
  Wijzigen: velden vullen uit `occurrence.event` (start/eind van de occurrence, rrule via `event.rrule?.raw`).
  Bewaren bouwt een `EventDraft` (timeZone `.current`) en roept `create(draft, in:)` of
  `update(occurrence, with:)`; daarna dismiss. Knop "Bewaar" uitgeschakeld bij lege titel of eind ≤ begin.
  Fouten tonen in een sectie onderaan.
