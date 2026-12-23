#!/usr/bin/env bash
# Dağıtılacak paketi üretir: Developer ID ile imzalar, Apple'a onaylatır (notarization) ve onayı pakete ekler.
# Yayımlamaz; çıkan zip'i GitHub sürümüne sen eklersin.
#
# Bir kez hazırlık (Apple Developer Program üyeliği gerekir):
#   1. Xcode → Settings → Accounts → Manage Certificates → "Developer ID Application" oluştur.
#   2. xcrun notarytool store-credentials OpenIsland
#      (Apple ID, takım kimliği ve uygulamaya özel parolayı terminalde kendin girersin; anahtar zincirinde kalır.)
# Sonra:
#   ./Scripts/release.sh
set -euo pipefail
cd "$(dirname "$0")/.."
PROFILE="${NOTARY_PROFILE:-OpenIsland}"
IDENTITY="${CODESIGN_IDENTITY:-$(security find-identity -v -p codesigning | sed -n 's/.*"\(Developer ID Application: [^"]*\)".*/\1/p' | head -n 1)}"
if [[ "$IDENTITY" != "Developer ID Application:"* ]]; then
  echo "Developer ID sertifikası bulunamadı. Hazırlık adımları bu dosyanın başında." >&2
  exit 1
fi
swift test
CODESIGN_IDENTITY="$IDENTITY" ./App/build.sh
APP=App/build/OpenIsland.app
VERSION="$(plutil -extract CFBundleShortVersionString raw "$APP/Contents/Info.plist")"
ZIP="App/build/OpenIsland-$VERSION.zip"
codesign --verify --deep --strict "$APP"
rm -f "$ZIP"
ditto -c -k --keepParent "$APP" "$ZIP"
xcrun notarytool submit "$ZIP" --keychain-profile "$PROFILE" --wait
xcrun stapler staple "$APP"
spctl --assess --type execute --verbose "$APP"
rm -f "$ZIP"
ditto -c -k --keepParent "$APP" "$ZIP"
echo "✅ $ZIP → GitHub'da v$VERSION etiketli sürüme ekle"
