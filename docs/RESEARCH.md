# Исследование TelegramMessenger/Dictator

Дата: 12 декабря 2026. Источник: https://github.com/TelegramMessenger/Dictator (лицензия MIT).

## Как устроена диктовка в Dictator

- Полный модуль диктовки занимает ~17 600 строк Swift и тесно связан с `HarnessCore`, `Loom` и агентной Linux-ВМ, поэтому в Dictr перенесены архитектура и алгоритмы, а не весь таргет.
- Точка входа: `Sources/HarnessCore/Dictation/` и `Sources/AgentHarnessApp/Dictation/`.

## Какая модель распознаёт речь

В `DictationRecognizer.swift` перечислены движки:

1. **`SpeechTranscriber` / `DictationTranscriber` (по умолчанию на macOS 26+)** — нативный `SpeechAnalyzer` из фреймворка Speech. Модели скачиваются системой Apple через `AssetInventory`, работают локально на устройстве. Живой текст в реальном времени достигается флагом `reportingOptions: [.volatileResults]`, пунктуация включается через `transcriptionOptions: [.punctuation]` у `DictationTranscriber`.
2. **`SFSpeechRecognizer`** — классический API Apple Speech для macOS 14–15, тоже поддерживает частичные (partial) результаты во время речи.
3. **`tinyasr`** (`https://github.com/dkaraush/tinyasr`, модель `en-ru-uk.tzf.gz` + Silero VAD, Rust) — опциональный плагин для более точного русского и украинского. В Dictator он собирается внутри ВМ и слушает порт. С 12 декабря 2026 у tinyasr есть лицензия **GPL-3.0-or-later** (включая модели), и в Dictr он подключён — см. ниже.
4. **`Whisper`** — запасной непотоковый вариант внутри ВМ, для живой диктовки не нужен.

## Решение по моделям в Dictr

- **Whisper исключён:** не поддерживает живой потоковый предпросмотр слов.
- **Основные варианты в настройках:** встроенный Apple Speech (нулевые зависимости), tinyasr и NVIDIA Parakeet TDT v3 / Ultra через `FluidInference/FluidAudio` (Apache 2.0, локальный CoreML на Neural Engine).
- **tinyasr в Dictr:** чтобы сам Dictr остался под MIT, tinyasr не линкуется в приложение, а работает отдельной программой `Helpers/tinyasr-helper` (GPL-3.0) и общается с Dictr только через stdin/stdout. В бандл кладётся одна модель `en-ru-uk` (~40 МБ вместе с Silero VAD и `tinypar`). WER по README tinyasr для русского — 5,47 % / 7,22 % (FLEURS, второй проход / поток).
- Для FluidAudio пользователь явно одобрил добавление внешнего SwiftPM-пакета `https://github.com/FluidInference/FluidAudio.git`. Модели загружаются с Hugging Face только при выборе Parakeet.

## Ключевые алгоритмы, которые воспроизводим

- **Глобальный Option (`DictationEventTap.swift`, `DictationGesture.swift`):**
  - `CGEventTap` в `.cgAnnotatedSessionEventTap` на `.flagsChanged` (режим `listenOnly`, чтобы не ломать системные сочетания) + `.keyDown`/`.keyUp`.
  - Если при зажатом `⌥` нажата любая другая клавиша (`⌥+Tab`, `⌥+A` и т.д.), сессия диктовки отменяется, а сочетание уходит приложению как обычно.
  - Клавиша `Esc` во время записи — отмена без вставки.
- **Мгновенный старт (`AppleAnalyzerRecognizer.swift`):**
  - Заранее подготавливается «запасной» экземпляр `SpeechAnalyzer` (`prepareToAnalyze`), чтобы при нажатии `⌥` не ждать инициализацию модели.
  - Звук приводится к моно Float32 16 кГц (`AVAudioConverter`), подаётся порциями по ~1920 сэмплов (120 мс).
  - Если финализация потока зависает, весь накопленный буфер прогоняется повторно (`analyzeSequence`).
- **Вставка текста (`DictationPaster.swift`):**
  - Перед вставкой делается снимок всех элементов и типов `NSPasteboard`.
  - Текст кладётся в буфер, эмулируется `⌘V` (код клавиши `V` определяется под текущую раскладку клавиатуры через `TISCopyCurrentKeyboardLayoutInputSource`, чтобы работало и на русской раскладке).
  - Через ~300 мс прежний буфер восстанавливается, если пользователь за это время сам ничего не копировал.
  - В защищённые поля паролей (`kAXSecureTextFieldSubrole`) вставка не выполняется.
- **HUD (`DictationHUD.swift`):**
  - Плавающий `NSPanel` (`statusBar` level, `nonactivatingPanel`, `ignoresMouseEvents`, `canJoinAllSpaces`), не перехватывающий фокус.
  - Компактная плашка-«островок» с живой волной точек + отдельная панель живого текста (финальные фразы + полупрозрачный промежуточный текст).
