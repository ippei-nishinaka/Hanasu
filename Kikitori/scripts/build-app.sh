#!/bin/zsh
# SwiftPM でビルドし、build/Kikitori.app にまとめて署名する。
# TCC（マイク・アクセシビリティ）の許可は署名に紐づくため、再ビルドしても許可が消えないよう
# 固定の署名IDを使う。SIGN_IDENTITY が未指定なら最初に見つかったコード署名IDを、無ければ ad-hoc を使う。
set -euo pipefail
cd "${0:A:h}/.."

# Command Line Tools 27 の macOS 27 SDK では SwiftUI の @State のマクロのプラグインが無くビルドできないため、
# SDKROOT が未指定で Xcode が無ければ、入っている macOS 26 系の SDK を使う。
if [ -z "${SDKROOT:-}" ] && [ "$(xcode-select -p)" = "/Library/Developer/CommandLineTools" ]; then
  SDK26=$(ls -d /Library/Developer/CommandLineTools/SDKs/MacOSX26.*.sdk 2>/dev/null | sort -V | tail -1)
  [ -n "$SDK26" ] && export SDKROOT="$SDK26" && echo "SDK: $SDKROOT"
fi
swift build -c release
BIN="$(swift build -c release --show-bin-path)/Kikitori"

APP=build/Kikitori.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/Kikitori"
cp Resources/Info.plist "$APP/Contents/Info.plist"
find Resources -name '*.json' -exec cp {} "$APP/Contents/Resources/" \; 2>/dev/null || true
cp Resources/AppIcon.icns "$APP/Contents/Resources/"   # アプリのアイコン（scripts/make-icon.sh で作る）
# llama.cpp（.gguf のモデル用）の動的ライブラリを同梱する。
mkdir -p "$APP/Contents/Frameworks"
LLAMA="$(dirname "$BIN")/llama.framework"
[ -d "$LLAMA" ] || LLAMA=".build/artifacts/kikitori/llama/llama.xcframework/macos-arm64_x86_64/llama.framework"
cp -R "$LLAMA" "$APP/Contents/Frameworks/"

# 署名 ID：SIGN_IDENTITY の指定 → Apple の開発用証明書（Apple Development）→ 最初に見つかったもの → ad-hoc の順に選ぶ。
IDS="$(security find-identity -v -p codesigning)"
IDENTITY="${SIGN_IDENTITY:-$(echo "$IDS" | awk -F'"' '/"Apple Development:/ {print $2; exit}')}"
IDENTITY="${IDENTITY:-$(echo "$IDS" | awk -F'"' 'NR==1 && /"/ {print $2}')}"
IDENTITY="${IDENTITY:--}"
ENT=Resources/Kikitori.entitlements
# Team ID の付いた証明書（Apple Development / Developer ID）なら、アプリと llama.framework が同じ Team ID になるので、
# ライブラリの検証を外す必要がない。外す設定（disable-library-validation）を除いた entitlements で署名する。
if [[ "$IDENTITY" == "Apple Development:"* || "$IDENTITY" == "Developer ID Application:"* ]]; then
  ENT="$(mktemp -t kv-ent).plist"
  cp Resources/Kikitori.entitlements "$ENT"
  /usr/libexec/PlistBuddy -c "Delete :com.apple.security.cs.disable-library-validation" "$ENT" 2>/dev/null || true
  echo "library validation: on"
fi
codesign --force --sign "$IDENTITY" --options runtime "$APP/Contents/Frameworks/llama.framework"
codesign --force --sign "$IDENTITY" --options runtime \
  --entitlements "$ENT" "$APP"
echo "signed with: $IDENTITY"
echo "built: $PWD/$APP"
