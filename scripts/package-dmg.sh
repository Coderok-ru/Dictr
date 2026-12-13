#!/usr/bin/env bash
# Сборка Dictr.app → подпись (Developer ID если есть) → стилизованный DMG → опциональная нотаризация.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

"$ROOT/scripts/build-app.sh"

APP="$ROOT/build/Dictr.app"
STAGE="$ROOT/build/dmg-stage"
DMG="$ROOT/build/Dictr.dmg"
BG="$ROOT/Resources/dmg/background.png"
VOLICON="$APP/Contents/Resources/AppIcon.icns"

# Для раздачи — Developer ID Application (хэш, чтобы не ломаться на дубликатах имён в связке).
if [ -z "${DIST_CODESIGN_IDENTITY:-}" ]; then
  DIST_IDENTITY="$(security find-identity -v -p codesigning 2>/dev/null \
    | grep -v CSSMERR \
    | grep 'Developer ID Application' \
    | grep -i 'Andrey Lyubichenko' \
    | head -n 1 \
    | awk '{print $2}')"
  if [ -z "${DIST_IDENTITY:-}" ]; then
    DIST_IDENTITY="$(security find-identity -v -p codesigning 2>/dev/null \
      | grep -v CSSMERR \
      | grep 'Developer ID Application' \
      | head -n 1 \
      | awk '{print $2}')"
  fi
else
  DIST_IDENTITY="$DIST_CODESIGN_IDENTITY"
fi
ENTITLEMENTS="$ROOT/Resources/Dictr.entitlements"
if [ -n "${DIST_IDENTITY:-}" ]; then
  echo "==> Переподпись для раздачи: $DIST_IDENTITY"
  codesign --force --options runtime --sign "$DIST_IDENTITY" --identifier app.dictr.mac.tinyasr-helper "$APP/Contents/Helpers/tinyasr-helper"
  codesign --force --options runtime --entitlements "$ENTITLEMENTS" --sign "$DIST_IDENTITY" --identifier app.dictr.mac "$APP"
  codesign --verify --deep --strict "$APP"
else
  echo "==> Developer ID не найден — в DMG пойдёт текущая подпись из build-app.sh"
  echo "    Задайте DIST_CODESIGN_IDENTITY=<SHA> для релиза."
fi

echo "==> Фон DMG…"
swift "$ROOT/scripts/make-dmg-background.swift" "$BG"

echo "==> DMG…"
rm -rf "$STAGE" "$DMG"
mkdir -p "$STAGE"
cp -R "$APP" "$STAGE/Dictr.app"

CREATE_DMG="$(command -v create-dmg || true)"
if [ -z "$CREATE_DMG" ] && [ -x /opt/homebrew/bin/create-dmg ]; then
  CREATE_DMG=/opt/homebrew/bin/create-dmg
fi

if [ -n "$CREATE_DMG" ]; then
  # Стилизованное окно: тёмный фон Dictr, иконка тома, стрелка «в Программы».
  "$CREATE_DMG" \
    --volname "Dictr" \
    --volicon "$VOLICON" \
    --background "$BG" \
    --window-pos 200 120 \
    --window-size 660 400 \
    --icon-size 128 \
    --text-size 12 \
    --icon "Dictr.app" 170 155 \
    --hide-extension "Dictr.app" \
    --app-drop-link 490 155 \
    --overwrite \
    "$DMG" \
    "$STAGE"
else
  echo "==> create-dmg не найден — простой DMG без оформления (brew install create-dmg)"
  ln -s /Applications "$STAGE/Applications"
  hdiutil create \
    -volname "Dictr" \
    -srcfolder "$STAGE" \
    -ov -format UDZO \
    "$DMG" >/dev/null
fi

rm -rf "$STAGE"
# Убираем build/Dictr.app — иначе рядом с /Applications появляется «вторая» программа.
LSREGISTER="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
"$LSREGISTER" -u "$APP" 2>/dev/null || true
rm -rf "$APP"
echo "==> Готово: $DMG"
echo "    Локальный .app удалён; рабочая копия — только /Applications/Dictr.app (из DMG или install-app)."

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
