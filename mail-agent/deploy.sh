#!/usr/bin/env bash
# Zet de mail-agent op Strongbad: code + systemd-units. Raakt .env NIET aan (daar staat het
# mailwachtwoord; dat zet Thijs zelf met ./wachtwoord.sh).
#   ./deploy.sh          bijwerken; timer blijft zoals hij was
#   ./deploy.sh --aan    daarna de timer aanzetten (elke 5 min)
set -euo pipefail
export COPYFILE_DISABLE=1
cd "$(dirname "$0")"
[ -f server.local ] || { echo "Maak eerst mail-agent/server.local (zie server.local.voorbeeld)."; exit 1; }
. ./server.local
DEST=/opt/strongbad/mailtijd-agent

python3 -m unittest -q test_mailagent test_lorre_followup

ssh -p "$PORT" "$VPS" "mkdir -p '$DEST'"
tar cf - --no-mac-metadata --exclude='._*' --exclude='__pycache__' \
    mailagent.py lorre_followup.py prompt-datawijs.txt .env.voorbeeld README.md \
    strongbad-mailtijd-agent.service strongbad-mailtijd-agent.timer \
  | ssh -p "$PORT" "$VPS" "tar xf - -C '$DEST' && find '$DEST' -name '._*' -delete"

ssh -p "$PORT" "$VPS" "bash -lc '
set -euo pipefail
cd $DEST
sudo install -m 644 strongbad-mailtijd-agent.service strongbad-mailtijd-agent.timer /etc/systemd/system/
sudo systemctl daemon-reload
if [ \"${1:-}\" = \"--aan\" ]; then
  [ -f .env ] || { echo \".env ontbreekt: eerst ./wachtwoord.sh\"; exit 1; }
  sudo systemctl enable --now strongbad-mailtijd-agent.timer
fi
systemctl list-timers --no-pager | grep mailtijd-agent || echo \"timer staat uit\"
'"
