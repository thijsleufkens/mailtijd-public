#!/usr/bin/env bash
# Zet het Soverin-mailwachtwoord in /opt/strongbad/mailtijd-agent/.env (600) op Strongbad.
# Het wachtwoord wordt hier gevraagd en via ssh-stdin doorgegeven; het komt niet op je scherm,
# niet in je shellgeschiedenis en niet in een bestand op de Mac.
set -euo pipefail
cd "$(dirname "$0")"
[ -f server.local ] || { echo "Maak eerst mail-agent/server.local (zie server.local.voorbeeld)."; exit 1; }
. ./server.local
DEST=/opt/strongbad/mailtijd-agent
read -r -s -p "Soverin-wachtwoord (app-wachtwoord) voor thijs@datawijs.nl: " PW; echo
[ -n "$PW" ] || { echo "Leeg; niets gedaan."; exit 1; }
{ grep -v '^IMAP_PASSWORD=' .env.voorbeeld; printf 'IMAP_PASSWORD=%s\n' "$PW"; } \
  | ssh -p "$PORT" "$VPS" "umask 077; cat > '$DEST/.env' && chmod 600 '$DEST/.env' && echo 'Opgeslagen in $DEST/.env'"
unset PW
