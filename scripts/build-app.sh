#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

TINYASR_REPO="https://github.com/dkaraush/tinyasr.git"
TINYASR_REV="70ba462fabf7683f1da0252f8223a94396aca4f6"
TINYASR_MODELS=(en-ru-uk.tzf silero_vad.onnx tinypar.tpar)
TINYASR_SRC="$ROOT/.cache/tinyasr"
CARGO="${CARGO:-$(command -v cargo || echo "$HOME/.cargo/bin/cargo")}"

echo "==> Сборка Dictr (release)…"
swift build -c release

echo "==> tinyasr ${TINYASR_REV:0:9}…"
if [ "$(git -C "$TINYASR_SRC" rev-parse HEAD 2>/dev/null)" != "$TINYASR_REV" ]; then
  rm -rf "$TINYASR_SRC"
  git init -q "$TINYASR_SRC"
  git -C "$TINYASR_SRC" remote add origin "$TINYASR_REPO"
  # Код и только нужные модели: остальные ~1,8 ГБ моделей не скачиваются.
  git -C "$TINYASR_SRC" sparse-checkout set --no-cone '/*' '!/models/*' '!/web/*' \
    $(printf "/models/%s.gz " "${TINYASR_MODELS[@]}")
  git -C "$TINYASR_SRC" fetch -q --depth 1 --filter=blob:none origin "$TINYASR_REV"
  git -C "$TINYASR_SRC" checkout -q --detach "$TINYASR_REV"
fi
[ -x "$CARGO" ] || { echo "Нужен Rust: https://rustup.rs" >&2; exit 1; }
"$CARGO" build -q --release \
  --manifest-path "$ROOT/Helpers/tinyasr-helper/Cargo.toml" \
  --target-dir "$ROOT/.cache/tinyasr-target"

APP="$ROOT/build/Dictr.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$APP/Contents/Helpers" "$APP/Contents/Resources/tinyasr"

cp ".build/release/Dictr" "$APP/Contents/MacOS/Dictr"
cp "Resources/Info.plist" "$APP/Contents/Info.plist"

cp "$ROOT/.cache/tinyasr-target/release/tinyasr-helper" "$APP/Contents/Helpers/tinyasr-helper"
for model in "${TINYASR_MODELS[@]}"; do
  gunzip -c "$TINYASR_SRC/models/$model.gz" > "$APP/Contents/Resources/tinyasr/$model"
done
cp "$TINYASR_SRC/LICENSE" "$APP/Contents/Resources/tinyasr/LICENSE"
cp "$ROOT/Helpers/tinyasr-helper/README.md" "$APP/Contents/Resources/tinyasr/README.md"

echo "==> Иконка приложения…"
ICON_PLIST="$(mktemp -t dictr-icon).plist"
xcrun actool "$ROOT/Resources/AppIcon.icon" \
  --compile "$APP/Contents/Resources" \
  --platform macosx \
  --target-device mac \
  --minimum-deployment-target 14.0 \
  --app-icon AppIcon \
  --output-partial-info-plist "$ICON_PLIST" \
  --standalone-icon-behavior all \
  --output-format human-readable-text \
  --errors >/dev/null 2>&1
/usr/libexec/PlistBuddy -c "Merge $ICON_PLIST" "$APP/Contents/Info.plist" >/dev/null
rm -f "$ICON_PLIST"

# Важно: локальная и релизная подпись должны быть одним Developer ID (FKD7Y4FR88).
# Скачок Apple Development ↔ Developer ID сбрасывает Универсальный доступ в TCC.
if [ -z "${CODESIGN_IDENTITY:-}" ]; then
  IDENTITY="$(security find-identity -v -p codesigning 2>/dev/null \
    | grep -v CSSMERR \
    | grep 'Developer ID Application' \
    | grep -i 'Andrey Lyubichenko' \
    | head -n 1 \
    | awk '{print $2}')"
  if [ -z "${IDENTITY:-}" ]; then
    IDENTITY="$(security find-identity -v -p codesigning 2>/dev/null \
      | grep -v CSSMERR \
      | sed -n 's/.*"\(Apple Development: .*\)"/\1/p' \
      | head -n 1)"
  fi
else
  IDENTITY="$CODESIGN_IDENTITY"
fi
IDENTITY="${IDENTITY:--}"
ENTITLEMENTS="$ROOT/Resources/Dictr.entitlements"
codesign --force --options runtime --sign "$IDENTITY" --identifier app.dictr.mac.tinyasr-helper "$APP/Contents/Helpers/tinyasr-helper" >/dev/null
codesign --force --options runtime --entitlements "$ENTITLEMENTS" --sign "$IDENTITY" --identifier app.dictr.mac "$APP" >/dev/null

echo "==> Готово: $APP (подпись: $IDENTITY)"
