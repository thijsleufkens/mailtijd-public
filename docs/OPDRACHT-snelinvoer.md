# Opdracht: afspraak snel invoeren in gewone taal

Implementeer `QuickAdd.parse` in `Sources/MailtijdKit/Smart/QuickAdd.swift`. Het doc-commentaar is de
specificatie; `Tests/MailtijdKitTests/QuickAddTests.swift` is de acceptatie (vaste "nu": zaterdag
19 december 2026 10:15, Europe/Amsterdam, week begint maandag).

Aanpak die werkt: tokeniseer op spaties (behoud originele tekst per token), markeer per token of het
"verbruikt" is door datum/tijd/duur/locatie, en bouw de titel uit de niet-verbruikte tokens. Werk
met een lijst kleine herkenners die elk vanaf positie i proberen te matchen (meerdere tokens mogen).
Bouw datums met `calendar.date(from: DateComponents(...))` en controleer dat dag/maand terugkomen
(anders ongeldig).
