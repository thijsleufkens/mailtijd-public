# Mailtijd mail-agent

Zet labels op nieuwe mail in de Soverin-inbox, zodat Mailtijd in **Vandaag** kan laten zien wat
aandacht nodig heeft. Draait op Strongbad als `strongbad-mailtijd-agent.timer` (elke 5 min).

- **Alleen labels.** IMAP-keywords: precies één `$MT_<categorie>` (actie, afspraak, klant, admin,
  kennis, melding, reclame) plus eventueel `$MT_belangrijk`, `$MT_phishing` en `$MT_koud`. Verplaatsen, verwijderen en versturen
  doet alleen Mailtijd, na een klik van Thijs. Berichten blijven ongelezen (BODY.PEEK). Enige uitzondering:
  het weekoverzicht (hieronder) APPENDt één eigen bericht in INBOX.
- **Eerst geleerde regels, dan vaste regels** (agenda-uitnodigingen, LinkedIn, eigen briefs → kennis, beehiiv/substack),
  de rest één voor één naar de host-Qwen via het luik (`klein`, denken aan, temperature 0, prompt
  `prompt-datawijs.txt`). Getest op 118 mails: 93% gelijk aan een handmatige beoordeling, 12/12
  actie-mails gevonden, ~2 s per mail.
- **Leert van correcties** (`$MT_handmatig`): als Thijs in de app een categorie corrigeert, leest de agent
  die correcties (INBOX + archief, 180 dagen) en maakt er regels van: afzenderadres → categorie (nieuwste
  wint) en bij ≥2 gelijke correcties per domein `@domein` → categorie (niet voor freemail). Geleerd gaat
  vóór de vaste regels, maar van Thijs' eigen adres en domeinen wordt geen regel gemaakt; recente correcties gaan ook als few-shot mee in het Qwen-prompt.
- **Wacht op antwoord** (`$MT_wacht`): hooguit één keer per uur kijkt de agent in de verzonden map
  (30 dagen) of een bericht met een vraag/verzoek in de eigen tekst (≥5 werkdagen oud) nog geen antwoord
  heeft; dan zet hij `$MT_wacht` en haalt hij het weg zodra er een antwoord is (op In-Reply-To/References
  of van een geadresseerde). Slaat eigen adres, noreply/no-reply, `*.digiboox.app` en mail zonder
  ontvangers over.
- **Weekoverzicht knowledge bank**: als de vorige digest ≥7 dagen geleden is én het maandag is (of
  `DIGEST=1`), vat Qwen de nieuwe berichten (max 40, 7 dagen) in de map die eindigt op "knowledge bank"
  samen en zet hij één bericht in INBOX met `$MT_kennis` (ongelezen): per nieuwsbrief afzender — onderwerp
  plus twee zinnen ("Voor Datawijs:"-relevantie).
- **Phishing is een vlag, geen categorie** (`$MT_phishing`, naast de categorie). Zo blijft "precies
  één categorie" gelden en kan een al gelabeld bericht hem achteraf krijgen. Verdacht als er om
  gegevens gevraagd wordt én minstens twee van: merk in de naam maar ander domein, geen aanhef met
  naam, urgentie/deadline. Daarnaast mag Qwen `"verdacht": true` zeggen. Verdacht is nooit
  belangrijk. In Vandaag staat zo'n bericht onder *Verdacht*, met alleen *Naar Ongewenst*; het komt
  nooit in een opruimgroep naar Archief.
- **Koude acquisitie** (`$MT_koud`): ongevraagd verkoopaanbod van een vreemde. Alleen als Qwen het zo
  noemt én er in Verzonden niets staat aan dat adres (of, buiten freemail, dat domein) en het bericht geen afmeldkop heeft (dan is het een nieuwsbrief). In Vandaag staat
  zo'n bericht onder *Koude acquisitie* met de knop *Naar Ongewenst*; de agent verplaatst niets. Een
  andere categorie kiezen in de app heft de markering op.
- Alleen standaardbibliotheek (Python 3.11+), geen venv, geen poort.
- Tijdstippen van follow-up en digest staan in `state.json` naast het script (`STATE_FILE` overschrijft).
- Afspraak in de app: `Sources/MailtijdKit/Smart/AgentLabels.swift`.

## Bedienen

Eerst eenmalig `server.local` maken (zie `server.local.voorbeeld`); de commando's hieronder
gebruiken `$VPS` en `$PORT` daaruit (`. ./server.local`).

```bash
./deploy.sh                 # code en units bijwerken
./wachtwoord.sh             # eenmalig: wachtwoord in .env op de VPS (Thijs zelf)
ssh -p $PORT $VPS 'cd /opt/strongbad/mailtijd-agent && set -a && . ./.env && DRY_RUN=1 python3 -I mailagent.py'   # proef, labelt niets
ssh -p $PORT $VPS 'cd /opt/strongbad/mailtijd-agent && set -a && . ./.env && DRY_RUN=1 RECHECK=1 DAYS=30 python3 -I mailagent.py'   # al gelabelde mail nalopen op phishing (zonder DRY_RUN: zet $MT_phishing)
ssh -p $PORT $VPS 'cd /opt/strongbad/mailtijd-agent && set -a && . ./.env && DRY_RUN=1 RECHECK=koud DAYS=30 python3 -I mailagent.py'   # idem voor koude acquisitie, met Qwen (zonder DRY_RUN: zet $MT_koud)
ssh -p $PORT $VPS 'cd /opt/strongbad/mailtijd-agent && set -a && . ./.env && DRY_RUN=1 DIGEST=1 python3 -I mailagent.py'   # proef weekoverzicht (logt alleen de tekst)
./deploy.sh --aan           # timer aan
ssh -p $PORT $VPS 'journalctl -u strongbad-mailtijd-agent --since today --no-pager | tail'
```

Labels terugdraaien kan met een `STORE -FLAGS` op de `$MT_`-keywords; de mail zelf verandert niet.
