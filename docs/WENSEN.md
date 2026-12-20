# Wensenlijst Mailtijd

**Stand 20 december 2026:** 1 t/m 4 gebouwd (eerste versie). Nog open: "voortaan altijd
doorsturen" per afzender, ontbrekende terugkerende facturen, conceptantwoorden, afspraakvoorstellen
uit mail, Lorre-verslag bij de afspraak in de agenda, Gmail via OAuth.

Vastgesteld met Thijs op 20 december 2026. Volgorde = prioriteit. Vaste regel voor alles hieronder:
geen definitieve acties (versturen, verwijderen, doorsturen) zonder expliciete go van Thijs.

## 1. Administratie: facturen naar Digiboox

Boekhouding loopt via Knab Boekhoudpakket (Digiboox). Het inbox-adres voor inkoopfacturen staat per account in de instellingen (veld Boekhouding).

- Knop **Naar boekhouding** bij een factuur (in het bericht en in Administratie): stuurt de mail
  met bijlagen door naar het Digiboox-adres en zet `$MT_geboekt` (of een eigen `$MT_doorgestuurd`).
- Per afzender **"voortaan altijd doorsturen"**: alleen na eenmalige expliciete toestemming per
  afzender, met een lijst in Instellingen die je kunt intrekken.
- Administratie toont dan wat nog niet is doorgestuurd; het kwartaalwerk wordt afletteren in Digiboox.
- Later: agent signaleert een ontbrekende terugkerende factuur; factuur met betaaltermijn komt in
  Actie nodig met vervaldatum.

## 2. Agent: opvolgen en leren van correcties

- **Opvolgen**: verzonden mail waarop na 5 werkdagen geen antwoord kwam → onder Opvolgen in Vandaag
  (alleen mail waarin een vraag of verzoek staat; geen bedankjes, geen nieuwsbrieven).
- **Leren van correcties**: een met de hand gewijzigde categorie (`CategoryMenu`) wordt een
  voorbeeld voor de agent: per afzender/domein een vaste regel, en een paar recente correcties
  als few-shot in de prompt.
- **Knowledge bank**: wekelijks een overzicht van wat er in de knowledge bank binnenkwam (kern per
  nieuwsbrief, wat relevant is voor Datawijs) naar Postgram en/of als kaart in Vandaag.
- Later: conceptantwoorden in Concepten voor Actie nodig; afspraakvoorstellen uit mail.

## 3. Meetings

- **Deelnemen**-knop bij afspraken met een Teams-, Zoom- of Meet-link, plus een melding een
  minuut voor de start.
- **Lorre-koppeling**: na een gesprek de transcriptie/samenvatting bij de afspraak, en met één
  klik een concept voor de follow-up-mail (in Concepten, niet versturen).

## 4. Gmail (Privé-profiel)

thijsleufkens@gmail.com is de actieve privémail; hoort in het Privé-profiel naast de Nuath-infobox.
- Eerste stap: IMAP/SMTP met een Google-app-wachtwoord (Thijs vult dat zelf in). Let op Gmail-
  eigenaardigheden: labels als mappen, `[Gmail]/Alle berichten`, archiveren = label Inbox weg.
- Eventueel later OAuth (eigen Google Cloud-project), als app-wachtwoorden lastig blijken.

## Niet: Microsoft 365

Besloten 20 december 2026: Microsoft 365 (o.a. Evoke) blijft in Outlook. Niet bouwen.
