#!/bin/zsh
# Bouwt soverin-mcp (MCP-server voor Soverin-mail en -agenda), zet hem in ~/.local/bin en
# ondertekent hem met je Apple Development-certificaat, zodat de sleutelhanger hem na een
# herbouw blijft herkennen. Eerste keer daarna: `soverin-mcp login` in een terminal.
set -euo pipefail
cd "$(dirname "$0")/.."
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
BUILD="${TMPDIR:-/tmp}/soverin-mcp-build"
swift build -c release --product soverin-mcp --scratch-path "$BUILD"
mkdir -p ~/.local/bin
cp "$BUILD/release/soverin-mcp" ~/.local/bin/soverin-mcp
ID=$(security find-identity -v -p codesigning | awk -F'"' '/Apple Development/ {print $2; exit}')
if [[ -n "$ID" ]]; then
  codesign --force --identifier nl.datawijs.soverin-mcp --sign "$ID" ~/.local/bin/soverin-mcp
  echo "Ondertekend met: $ID"
fi
echo "Geïnstalleerd: ~/.local/bin/soverin-mcp"
