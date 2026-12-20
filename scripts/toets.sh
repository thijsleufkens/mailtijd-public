#!/usr/bin/env bash
# Draait de MailtijdKit-tests in een Swift-container op Linux.
# Geheugen is begrensd: de VPS heeft 8 GB en draait twintig andere diensten.
# Gebruik: scripts/toets.sh [extra swift test-argumenten, bv. --filter MIME]
set -euo pipefail
cd "$(dirname "$0")/.."
NET_ARGS=()
if [[ -n "${MAILTIJD_NET:-}" ]]; then NET_ARGS=(--network "$MAILTIJD_NET"); fi
exec docker run --rm --memory=1800m --memory-swap=2600m --cpus=2 \
  "${NET_ARGS[@]}" \
  -e MAILTIJD_IMAP_HOST -e MAILTIJD_CALDAV_URL \
  -v "$PWD":/src -v mailtijd-build:/src/.build -w /src \
  swift:6.2-noble swift test -j 2 "$@"
