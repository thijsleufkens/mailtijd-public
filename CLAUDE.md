# CLAUDE.md — Mailtijd

Mail- en agenda-app (iOS + macOS, SwiftUI) voor Datawijs bij Soverin. Zie `README.md` voor wat
erin zit, `docs/OPDRACHT-*.md` voor de opdrachten en `docs/BRIEF-UI.md` voor de UI-richting.

## Bouwen en toetsen (Mac)

- App bouwen en starten: `scripts/mac-start.sh` (of `--bouw`). Xcode-project komt uit
  `project.yml` via xcodegen; het `.xcodeproj` staat niet in git.
- Kern-tests: `swift test` (lokaal) of `scripts/toets.sh` (Linux-container, zo draait de VPS-agent).
- Werkmap voor één worker: `scripts/werkmap.sh <naam> <bronbestand> <testbestand> <opdracht.md>`
  → `~/mailtijd-werk/<naam>` met alleen de kern, één test en de opdracht.

## Bouwers: Claude ontwerpt, Vibe en Qwen bouwen

Claude (jij) schrijft de opdracht en de tests en beoordeelt het resultaat. Bouwwerk mag naar
**Mistral Vibe** of **Qwen**; die draaien **hier op de Mac**, zodat ze zelf kunnen bouwen en
toetsen. Qwen is een goede uitvoerder en een slechte beoordelaar: zijn eigen groen telt niet,
jouw tests en `scripts/mac-start.sh --bouw` beslissen.

```bash
# Altijd eerst: xcode-select wijst naar de CommandLineTools, en die hebben geen XCTest.
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer

# Mistral Vibe (Thijs' Mistral-abonnement), headless in een map:
vibe -p "$(cat OPDRACHT.md)" --workdir ~/mailtijd-werk/<naam> --trust \
     --approval-policy accept-edits --max-turns 40 --time-limit 1800 --output-dir /tmp/vibe-<naam>

# Qwen (gratis host-Qwen op Strongbad, via de tunnel op 127.0.0.1:8901). Altijd --agent werker:
# de standaard-agent mag niet bewerken en leest dan alleen.
curl -sf -m 5 http://127.0.0.1:8901/_proxy >/dev/null && \
  cd ~/mailtijd-werk/<naam> && opencode run --agent werker "$(cat OPDRACHT.md)"
```

- **Wat de bouwers zelf mogen draaien:** Vibe heeft in `accept-edits` alleen een allowlist
  (`swift build`, `swift test`, `scripts/toets.sh`, `scripts/mac-start.sh --bouw`, `xcodegen`,
  `git status/diff/log`); de werker van Qwen ongeveer hetzelfde. Laat ze dus met die
  commando's toetsen, en zet in de opdracht welk commando. Andere shell wordt geweigerd: zo bedoeld.
- **Qwen hangt zonder output?** Een request over een net verbroken tunnel blijft tot 10 min
  hangen. Stop het proces en start opnieuw.

- **Kern (`Sources/MailtijdKit`)**: geef de worker een werkmap (`scripts/werkmap.sh`), niet de
  repo. Daarna zelf de diff lezen en terugzetten.
- **App/UI (`App/`)**: laat de worker op een eigen git-worktree/branch werken, nooit tegelijk met
  jou in dezelfde bestanden. Bouwen met `scripts/mac-start.sh --bouw`.
- **Vibe-modellen**: standaard Mistral 5 Flash; voor kleine, mechanische klussen
  `--model mistral-5-0-nano`. Alleen die twee zijn toegestaan (`allowed_models` in
  `~/.vibe/config.toml`); Large 4 is duurder en slechter, niet gebruiken.
- **Qwen-sloten**: het luik laat max 2 verzoeken tegelijk door voor álle Strongbad-diensten
  (fair use). Draai dus hooguit één Qwen-worker tegelijk.
- **Werkt het niet?** `curl -s http://127.0.0.1:8901/_proxy` (tunnel = LaunchAgent
  `nl.thijsleufkens.qwen-tunnel`, log `/tmp/qwen-tunnel.log`). Vibe zegt "Sign in": Thijs logt
  opnieuw in met `vibe` in een terminal.

## Strongbad (de VPS)

Bereikbaar vanaf de Mac via ssh (adres in `mail-agent/server.local`, niet in git). De VPS-agent heeft een clone in
`/home/agent/workspace/mailtijd` en werkt op `agent/…`-branches. Alles over de server staat in
`../Strongbad/CLAUDE.md`; Qwen vanaf de Mac in `../Strongbad/docs/runbooks/host-qwen.md`.
