#!/usr/bin/env bash
# Start Dovecot + Radicale voor de integratietests op een eigen docker-netwerk (geen poorten naar buiten).
set -euo pipefail
cd "$(dirname "$0")"
docker network inspect mailtijd-test >/dev/null 2>&1 || docker network create mailtijd-test >/dev/null
docker rm -f mailtijd-dovecot mailtijd-radicale >/dev/null 2>&1 || true
docker run -d --name mailtijd-dovecot --network mailtijd-test --memory=200m \
  --tmpfs /srv/mail:uid=1000,gid=1000,mode=0770 \
  -v "$PWD/dovecot.conf":/etc/dovecot/dovecot.conf:ro dovecot/dovecot:2.3.21 >/dev/null
docker run -d --name mailtijd-radicale --network mailtijd-test --memory=200m \
  tomsquest/docker-radicale:3.2.3.0 >/dev/null
sleep 4
docker logs mailtijd-dovecot 2>&1 | tail -3
docker logs mailtijd-radicale 2>&1 | tail -3
