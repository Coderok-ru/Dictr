#!/usr/bin/env bash
# Сборка Dictr.app → подпись (Developer ID если есть) → DMG → опциональная нотаризация.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

"$ROOT/scripts/build-app.sh"

APP="$ROOT/build/Dictr.app"
STAGE="$ROOT/build/dmg-stage"
DMG="$ROOT/build/Dictr.dmg"
VOL="Dictr"

# Для раздачи предпочтителен Developer ID Application (стабильный TCC + Gatekeeper).
DIST_IDENTITY="${DIST_CODESIGN_IDENTITY:-$(security find-identity -v -p codesigning 2>/dev/null | grep -v CSSMERR | sed -n 's/.*"\(Developer ID Application: .*\)"/\1/p' | head -n 1)}"
if [ -n "${DIST_IDENTITY:-}" ]; then
  echo "==> Переподпись для раздачи: $DIST_IDENTITY"
  codesign --force --options runtime --sign "$DIST_IDENTITY" --identifier app.dictr.mac.tinyasr-helper "$APP/Contents/Helpers/tinyasr-helper"
  codesign --force --options runtime --sign "$DIST_IDENTITY" --identifier app.dictr.mac "$APP"
  codesign --verify --deep --strict "$APP"
else
  echo "==> Developer ID не найден — в DMG пойдёт текущая подпись из build-app.sh"
  echo "    Задайте DIST_CODESIGN_IDENTITY='Developer ID Application: …' для релиза."
fi

echo "==> DMG…"
rm -rf "$STAGE" "$DMG"
mkdir -p "$STAGE"
cp -R "$APP" "$STAGE/Dictr.app"
ln -s /Applications "$STAGE/Applications"

hdiutil create \
  -volname "$VOL" \
  -srcfolder "$STAGE" \
  -ov -format UDZO \
  "$DMG" >/dev/null

rm -rf "$STAGE"
echo "==> Готово: $DMG"

# Нотаризация: нужен профиль notarytool (xcrun notarytool store-credentials).
#   NOTARY_PROFILE=Dictr ./scripts/package-dmg.sh
if [ -n "${NOTARY_PROFILE:-}" ]; then
  echo "==> Нотаризация (профиль $NOTARY_PROFILE)…"
  xcrun notarytool submit "$DMG" --keychain-profile "$NOTARY_PROFILE" --wait
  xcrun stapler staple "$DMG"
  xcrun stapler staple "$APP" || true
  echo "==> Нотаризация завершена"
else
  echo "==> Нотаризация пропущена (задайте NOTARY_PROFILE=… для Gatekeeper без предупреждений)"
fi
