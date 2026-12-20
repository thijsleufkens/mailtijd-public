#!/usr/bin/env bash
# Wacht tot het CI-log van de huidige HEAD op ci-log/<branch> staat en toont de fouten.
# Gebruik: scripts/ci-log.sh [max-minuten]
set -uo pipefail
cd "$(dirname "$0")/.."
branch=$(git rev-parse --abbrev-ref HEAD)
sha=$(git rev-parse HEAD)
max=${1:-40}
for ((i=0; i<max*2; i++)); do
  git fetch -q origin "+refs/heads/ci-log/$branch:refs/remotes/origin/ci-log/$branch" 2>/dev/null
  if git show "origin/ci-log/$branch:COMMIT" 2>/dev/null | grep -q "^$sha"; then
    for f in pakket macos ios; do
      echo "=== $f"
      git show "origin/ci-log/$branch:$f-samenvatting.txt" 2>/dev/null \
        | grep -E "error:|BUILD|Test run with|✘" | sed 's#/Users/runner/work/mailtijd/mailtijd/##' | sort -u | head -60
    done
    exit 0
  fi
  sleep 30
done
echo "Geen log voor $sha na $max minuten"; exit 1
