# Mailtijd

Eigen mail- en agenda-app voor iPhone, iPad en Mac. Gemaakt voor de werkmail en werkagenda van
Datawijs bij Soverin (IMAP/SMTP + CalDAV in Soverin Suite), met profielen Zakelijk en Privé. Werkt
ook met Gmail (app-wachtwoord), one.com en andere IMAP-servers.

Waarom: Thunderbird bestaat niet op iOS, eM Client is betaald op de Mac, Outlook kan geen CalDAV
en Canary stuurt bij push je inloggegevens naar hun server. Mailtijd praat rechtstreeks met je
mailserver, zonder tussenpartij.

![Vandaag](docs/screenshots/vandaag.jpg)

| Inbox | Agenda |
|---|---|
| ![Inbox](docs/screenshots/inbox.jpg) | ![Agenda](docs/screenshots/agenda.jpg) |

*Screenshots met een verzonnen account (lokale testservers uit `scripts/integratie`).*

## Wat erin zit

- **Mail**: inbox en alle mappen (ook die uit de M365-import), live nieuwe post via IMAP IDLE,
  veeg om te archiveren/verwijderen/markeren met *ongedaan maken*, zoeken op de server,
  antwoorden met citaat, doorsturen met bijlagen, concepten, handtekening.
- **Veilig lezen**: HTML zonder JavaScript, externe afbeeldingen (trackingpixels) standaard
  geblokkeerd, per afzender toe te staan; uitschrijflink als knop; citaten ingeklapt.
- **Agenda**: weekstrook, dagweergave met tijdlijn, lijst; aanmaken, wijzigen, verwijderen
  (ook één voorkomen van een reeks); herhalingen, uitzonderingen, Windows-tijdzones uit de
  Microsoft-import.
- **Samen**: kaart "volgende afspraak" bovenaan de inbox met *Deelnemen*-knop (Teams, Meet,
  Zoom, Soverin Talk); uitnodigingen in mail accepteren in één tik, met antwoord aan de organisator.
- **Vandaag** (zoals Things): afspraken van vandaag, belangrijk ongelezen, opvolgen en wat
  terugkomt uit snooze, op één rustig scherm.
- **Wat Gmail en Outlook goed doen**, zonder server of AI: inbox gesplitst in Belangrijk/Overig
  (op basis van met wie je mailt, met "Altijd naar…"), gesprekken, snoozen, versturen ongedaan
  maken (instelbaar), later versturen, zoekoperatoren (`van:`, `aan:`, `onderwerp:`, `bijlage`,
  `ongelezen`, `voor:`, `na:`).
- **Snel** (zoals Notion/Linear): ⌘K-commandopalet; op de Mac Gmail-toetsen j/k/e/#/r/a/f/s/u/c/h//;
  afspraak in gewone taal ("vrijdag 10-11 review in Utrecht") met live voorbeeld.
- **Meldingen**: lokaal (achtergrondverversing op iOS, IDLE op de Mac). Geen pushserver. Een
  minuut voor een online vergadering een melding met *Deelnemen*.
- **Administratie**: openstaande facturen per kwartaal, met *Geboekt* en *Naar boekhouding*
  (stuurt de factuur door naar het inbox-adres van je boekhoudpakket).
- **Wacht op antwoord**: verstuurde mail met een vraag waar na vijf werkdagen nog geen antwoord op
  is, met een knop voor een herinnering.
- **Categorieën en opruimen**: Vandaag en Opruimen gebruiken de labels die de mail-agent zet
  (actie, afspraak, klant, administratie, kennis, melding, reclame). Een verkeerde categorie
  corrigeer je met de hand; de agent leert daarvan.

## Wat Mailtijd bewust níet doet

De app zelf: geen eigen server, geen analytics, geen AI, geen iCloud-sync. Alles gebeurt op het
apparaat, rechtstreeks met je mailserver. Wachtwoorden staan alleen in de
sleutelhanger van het apparaat (`ThisDeviceOnly`). Geen STARTTLS: alleen TLS vanaf de eerste byte
(IMAP 993, SMTP 465), dus geen downgrade-aanval mogelijk.

## Mail-agent (optioneel)

`mail-agent/` is een los Python-script voor je eigen server. Het zet elke vijf minuten labels
(IMAP-keywords) op nieuwe mail, met vaste regels en een taalmodel dat op diezelfde server draait
(Qwen); er gaat geen mail naar een externe AI-dienst. Daarnaast markeert het verstuurde mail die
op antwoord wacht, maakt het wekelijks een overzicht van nieuwsbrieven en zet het na een opgenomen
gesprek een concept-follow-up klaar. Het zet alleen labels en concepten: verplaatsen, verwijderen
en versturen doet alleen de app, na een klik. Zonder agent werkt Mailtijd gewoon, alleen zonder
categorieën. Zie `mail-agent/README.md`.

## Bouwen

```bash
brew install xcodegen
xcodegen            # maakt Mailtijd.xcodeproj uit project.yml
open Mailtijd.xcodeproj
```

Vul in `project.yml` je `DEVELOPMENT_TEAM` in (of kies het team in Xcode), kies het schema
`Mailtijd-iOS` of `Mailtijd-macOS` en draai. Bij de eerste start vraagt de app om:

| Veld | Waar vind je het |
|---|---|
| E-mailadres + app-wachtwoord | my.soverin.net → Beveiliging → app-wachtwoorden |
| Suite-adres | `https://<naam>.suite.soverin.nl/remote.php/dav` (staat in Soverin Suite) |
| LOGIN-code + app-wachtwoord agenda | Soverin Suite → Instellingen → Beveiliging → Apparaten en sessies |

## Opbouw

```
Sources/MailtijdKit/   protocollen, zonder afhankelijkheden (IMAP, SMTP, MIME, CalDAV, iCalendar)
Tests/                 129 tests, waarvan 3 tegen echte Dovecot + Radicale
App/Shared/            SwiftUI-app (iOS + macOS)
scripts/toets.sh       tests draaien op Linux in docker (zo werkt de agent op de VPS)
scripts/integratie/    Dovecot + Radicale voor de integratietests
.github/workflows/     bouwt iOS + Mac op een macOS-runner; log op branch ci-log/<branch>
```

Zonder Xcode te openen: `scripts/mac-start.sh` bouwt de Mac-app (ad-hoc ondertekend, in
`~/Library/Caches/mailtijd-build`) en start hem opnieuw; `--bouw` alleen bouwen.

Tests op de Mac: `swift test`. Integratietests: `scripts/integratie/start.sh` en dan
`MAILTIJD_NET=mailtijd-test MAILTIJD_IMAP_HOST=mailtijd-dovecot MAILTIJD_CALDAV_URL=http://mailtijd-radicale:5232/ scripts/toets.sh`.
