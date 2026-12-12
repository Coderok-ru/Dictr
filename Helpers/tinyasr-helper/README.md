# tinyasr-helper

Отдельный процесс Dictr для живого распознавания речи моделью [tinyasr](https://github.com/dkaraush/tinyasr).

- **Лицензия:** GPL-3.0-or-later, как у tinyasr и его моделей (текст — `LICENSE`). Dictr запускает хелпер как самостоятельную программу и общается с ним только через stdin/stdout, поэтому сам Dictr остаётся под MIT.
- **Исходники tinyasr:** https://github.com/dkaraush/tinyasr, коммит `70ba462fabf7683f1da0252f8223a94396aca4f6`.
- **Модели в бандле:** `en-ru-uk.tzf` (английский, русский, украинский), `silero_vad.onnx` (Silero VAD, MIT), `tinypar.tpar` (разбиение на абзацы).

## Протокол

1. При запуске хелпер загружает модели и пишет `{"ok":true,"langs":["en","ru","uk"]}` или `{"error":"..."}`.
2. Запрос — строка `transcribe <lang>` (`ru`, `en`, `uk` или `auto`).
3. Затем звук: моно float32 little-endian, 16 кГц, до метки `0x7FC0DEAD` (завершить) или `0x7FC0BEEF` (отменить).
4. Ответы: `{"committed":"...","volatile":"..."}` во время речи, в конце `{"final":"..."}` или `{"cancelled":true}`.

## Сборка

`scripts/build-app.sh` скачивает tinyasr в `.cache/tinyasr` и собирает хелпер:

```bash
cargo build --release --manifest-path Helpers/tinyasr-helper/Cargo.toml --target-dir .cache/tinyasr-target
```
