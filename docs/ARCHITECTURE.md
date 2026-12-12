# Архитектура Dictr

## Конвейер данных

```
Нажатие / удержание ⌥
        │
        ▼
ShortcutMonitor (CGEventTap: flagsChanged + keyDown)
        │
        ├─► HUDController ──► DotScopeMetalView (волна точек на Metal; pause вне записи)
        │
        ▼
AudioCapture (AVAudioEngine → моно Float32 16 кГц, опциональный выбор микрофона)
        │
        ├─► RMS ─────► HUDController.meter
        │
        ▼
Активный движок (SpeechRecognizing):
  • SpeechEngine   (macOS 26+: SpeechAnalyzer + DictationTranscriber)
  • TinyAsrEngine  (процесс tinyasr-helper, stdin/stdout)
  • ParakeetEngine (FluidAudio SlidingWindowAsrManager на ANE)
        │
        ▼
Отпускание ⌥ → finish() (таймаут ~4 с)
        │
        ▼
CleanupCoordinator (опционально, opt-in)
  • insertThenRevise: TextInserter сразу → LLM → AX-замена
  • cleanThenPaste:   LLM → TextInserter
        │
        ▼
TextInserter (AX kAXSelectedText, иначе ⌘V + restore pasteboard)
HistoryStore (последние фразы для панели меню)
```

## Модули

- `Sources/Dictr/DictrApp.swift` — AppKit entry, `AppModel` и `sessionID`.
- `Sources/DictrCore/` — чистые утилиты без UI: `DictationCleanup`, `CleanupClient`, `KeychainStore`.
- `Sources/Dictr/Core/Cleanup/` — `CleanupCoordinator`, `CleanupReplacer` (AX-якорь и замена).
- `Sources/Dictr/Core/ShortcutMonitor.swift` — глобальный жест `⌥`.
- `Sources/Dictr/Core/AudioCapture.swift` + `MicrophoneStore.swift` — захват и выбор входа.
- `Sources/Dictr/Core/TextInserter.swift` — AX / ⌘V вставка.
- `Sources/Dictr/Core/HistoryStore.swift` — история диктовок.
- `Sources/Dictr/Core/LatencyStore.swift` — локальная телеметрия ASR / paste / cleanup.
- `scripts/package-dmg.sh` — DMG + опциональная нотаризация.
- `Sources/Dictr/Core/Animation/` — DotScope Metal HUD (порт Dictator MIT).
- `Sources/Dictr/UI/` — настройки (Главная, Диктовка) и status panel.

## Обработка с ИИ

Opt-in. Ключ в Keychain. OpenAI-compatible `POST {baseURL}/chat/completions`.  
Валидация ответа — порт `DictationCleanup.accept` из Dictator.  
По умолчанию режим **insertThenRevise**: сырой текст сразу в поле, правка подменяет фрагмент через AX.

## Почему без Whisper и без облачного ASR по умолчанию

- Whisper плохо подходит для потоковой диктовки.
- ASR всегда локальный; в сеть уходит только текст при включённой AI-правке.
