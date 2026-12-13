#!/usr/bin/env bash
# Ставит Dictr только в /Applications и убирает build/Dictr.app,
# чтобы Launch Services / Spotlight не показывали две копии.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

LSREGISTER="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"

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

echo "==> Ставлю в /Applications (единственная копия)…"
rm -rf "$APP_DST"
# Перенос, не копия: после установки build/Dictr.app не остаётся.
mv "$APP_SRC" "$APP_DST"
"$LSREGISTER" -u "$APP_SRC" 2>/dev/null || true
"$LSREGISTER" -f "$APP_DST" >/dev/null 2>&1 || true

VERSION=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP_DST/Contents/Info.plist")
BUILD=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$APP_DST/Contents/Info.plist")
echo "==> Готово: $APP_DST ($VERSION build $BUILD)"
echo "    Автообновление ставит обновления только сюда."

if [ "$OPEN_AFTER" = 1 ]; then
  open "$APP_DST"
fi
