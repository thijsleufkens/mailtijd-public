#!/bin/zsh
# Bouwt de Mac-app en start hem opnieuw, zonder Xcode te openen.
# Ondertekent met je Apple Development-certificaat (of ad-hoc als dat er niet is).
#
#   scripts/mac-start.sh          bouwen en (opnieuw) starten
#   scripts/mac-start.sh --bouw   alleen bouwen
set -euo pipefail

cd "$(dirname "$0")/.."
export DEVELOPER_DIR=${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}
DD="${MAILTIJD_DD:-$HOME/Library/Caches/mailtijd-build}"   # buiten Dropbox; eigen map per worker via MAILTIJD_DD
APP="$DD/Build/Products/Debug/Mailtijd.app"

# Project opnieuw maken als project.yml nieuwer is (of het project ontbreekt).
if [[ ! -d Mailtijd.xcodeproj || project.yml -nt Mailtijd.xcodeproj/project.pbxproj ]]; then
  xcodegen -q
fi

LOG="$DD/laatste-bouw.log"
mkdir -p "$DD"
# Onderteken met een vast ontwikkelcertificaat als dat er is. Ad-hoc krijgt elke build een
# andere handtekening, en dan vraagt de sleutelhanger bij elke start opnieuw om toestemming.
ID=$(security find-identity -v -p codesigning | awk -F'"' '/Apple Development/ {print $2; exit}')
SIGN=(CODE_SIGN_IDENTITY=- DEVELOPMENT_TEAM=)
if [[ -n "$ID" ]]; then
  SIGN=(CODE_SIGN_STYLE=Manual "CODE_SIGN_IDENTITY=$ID" DEVELOPMENT_TEAM= PROVISIONING_PROFILE_SPECIFIER=)
fi
if ! xcodebuild -project Mailtijd.xcodeproj -scheme Mailtijd-macOS -configuration Debug \
     -derivedDataPath "$DD" "${SIGN[@]}" build > "$LOG" 2>&1; then
  grep -E "error:" "$LOG" | sort -u
  echo "Bouwen mislukt; volledige log: $LOG"
  exit 1
fi
echo "Gebouwd: $APP"
[[ "${1:-}" == "--bouw" ]] && exit 0

# Draaiende Mac-versie netjes afsluiten (de iOS-simulator blijft staan).
if pgrep -f "Mailtijd.app/Contents/MacOS/Mailtijd" >/dev/null; then
  osascript -e 'tell application id "nl.datawijs.mailtijd" to quit' >/dev/null 2>&1 || true
fi
for _ in {1..60}; do
  pgrep -f "Mailtijd.app/Contents/MacOS/Mailtijd" >/dev/null || break
  sleep 0.25
done
if pgrep -f "Mailtijd.app/Contents/MacOS/Mailtijd" >/dev/null; then
  echo "Mailtijd sluit niet af (open venster of vraag?). Sluit het zelf en draai dit opnieuw." >&2
  exit 1
fi
# Vaste plek in ~/Applications, zodat Spotlight en het Dock altijd deze versie openen
# (de bouwmap in ~/Library/Caches doorzoekt Spotlight niet). Workers (MAILTIJD_DD) slaan dit over.
if [[ -z "${MAILTIJD_DD:-}" ]]; then
  mkdir -p "$HOME/Applications"
  rm -rf "$HOME/Applications/Mailtijd.app"
  ditto "$APP" "$HOME/Applications/Mailtijd.app"
  APP="$HOME/Applications/Mailtijd.app"
fi
open "$APP"
echo "Gestart: $APP"
