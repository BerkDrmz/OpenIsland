#!/usr/bin/env bash
# Web oynatıcı desteği: MediaBridge kitaplığını derler, imzalar ve betiğiyle birlikte hedef klasöre koyar.
#   Scripts/build-media-bridge.sh <OpenIsland.app/Contents/Resources> [imza kimliği]
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT="$1/MediaBridge"
IDENTITY="${2:--}"
mkdir -p "$OUT"
# /usr/bin/perl arm64e/x86_64 çalışır; kitaplık her Mac'te yüklenebilmeli.
clang -dynamiclib -fobjc-arc -Os -Wall -Werror -fvisibility=hidden -mmacosx-version-min=14.0 \
  -arch arm64 -arch arm64e -arch x86_64 -framework Foundation -install_name @rpath/MediaBridge.dylib \
  "$ROOT/Support/MediaBridge/MediaBridge.m" -o "$OUT/MediaBridge.dylib"
cp "$ROOT/Support/MediaBridge/media-bridge.pl" "$OUT/"
TIMESTAMP="--timestamp=none"
[[ "$IDENTITY" == "Developer ID Application:"* ]] && TIMESTAMP="--timestamp"
codesign --force --options runtime "$TIMESTAMP" --sign "$IDENTITY" "$OUT/MediaBridge.dylib"
