#!/usr/bin/env bash
# Maakt ~/mailtijd-werk/<naam>: kopie van de kern + één testbestand + opdracht, voor een worker-agent.
# Gebruik: scripts/werkmap.sh <naam> <toegestaan-bronbestand> <testbestand> <opdracht.md>
set -euo pipefail
cd "$(dirname "$0")/.."
naam=$1; bron=$2; test=$3; opdracht=$4
W=~/mailtijd-werk/$naam
rm -rf "$W"; mkdir -p "$W/Tests/MailtijdKitTests" "$W/scripts"
cp Package.swift "$W/"; cp -r Sources "$W/"
cp "$test" "$W/Tests/MailtijdKitTests/"
sed "s/mailtijd-build:/mailtijd-build-$naam:/" scripts/toets.sh > "$W/scripts/toets.sh"; chmod +x "$W/scripts/toets.sh"
cp "$opdracht" "$W/OPDRACHT.md"
cat >> "$W/OPDRACHT.md" <<EOT

## Algemene regels
- Je mag ALLEEN \`$bron\` wijzigen. Niet de tests, niet de andere bronbestanden, niet Package.swift of het script.
- Signaturen niet wijzigen. Alleen Foundation. Swift 6 strict concurrency: geen globale \`var\`.
- Toetsen: \`scripts/toets.sh\` (swift test in docker; eerste keer ~4 min). Draai het, lees fouten, verbeter, herhaal.
- Stop zodra alle tests groen zijn, of na 8 toetsrondes. Meld dan kort wat er nog faalt.
EOT
echo "$W"
