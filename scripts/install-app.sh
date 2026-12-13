#!/usr/bin/env bash
# Ставит Dictr только в /Applications — одна рабочая копия.
# Локальный build/Dictr.app остаётся артефактом сборки, но не запускается как «вторая программа».
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

BUILD_FIRST=1
OPEN_AFTER=1
for arg in "$@"; do
  case "$arg" in
    --no-build) BUILD_FIRST=0 ;;
    --no-open) OPEN_AFTER=0 ;;
  esac
done

if [ "$BUILD_FIRST" = 1 ]; then
  "$ROOT/scripts/build-app.sh"
fi

APP_SRC="$ROOT/build/Dictr.app"
APP_DST="/Applications/Dictr.app"

if [ ! -d "$APP_SRC" ]; then
  echo "Нет $APP_SRC — сначала ./scripts/build-app.sh" >&2
  exit 1
fi

echo "==> Останавливаю Dictr…"
pkill -x Dictr 2>/dev/null || true
sleep 0.4

echo "==> Ставлю в /Applications (единственная рабочая копия)…"
rm -rf "$APP_DST"
cp -R "$APP_SRC" "$APP_DST"

VERSION=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP_DST/Contents/Info.plist")
BUILD=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$APP_DST/Contents/Info.plist")
echo "==> Готово: $APP_DST ($VERSION build $BUILD)"
echo "    Автообновление качает DMG из GitHub Releases в эту же папку."
echo "    Не запускайте $APP_SRC параллельно — будет конфликт разрешений."

if [ "$OPEN_AFTER" = 1 ]; then
  open "$APP_DST"
fi
