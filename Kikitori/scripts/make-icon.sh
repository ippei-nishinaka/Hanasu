#!/bin/zsh
# アプリのアイコン（Resources/AppIcon.icns）を作り直す。scripts/make-icon.swift で 1024px の絵を描き、各サイズにして icns にまとめる。
set -euo pipefail
cd "${0:A:h}/.."
TMP="$(mktemp -d)"
swiftc -O scripts/make-icon.swift -o "$TMP/draw"
"$TMP/draw" "$TMP/icon.png"
sips -z 1024 1024 "$TMP/icon.png" --out "$TMP/icon.png" >/dev/null
SET="$TMP/AppIcon.iconset"; mkdir -p "$SET"
for s in 16 32 128 256 512; do
  sips -z $s $s "$TMP/icon.png" --out "$SET/icon_${s}x${s}.png" >/dev/null
  sips -z $((s*2)) $((s*2)) "$TMP/icon.png" --out "$SET/icon_${s}x${s}@2x.png" >/dev/null
done
iconutil -c icns "$SET" -o Resources/AppIcon.icns
echo "made: Resources/AppIcon.icns"
