import AppKit
import ApplicationServices
import AVFAudio
import AVFoundation
import Speech

struct PermissionSnapshot: Equatable {
    var microphone: Bool
    var speech: Bool
    var accessibility: Bool

    var allGranted: Bool { microphone && speech && accessibility }

    /// Распознавание речи нужно только движку Apple Speech.
    func isReady(for model: SpeechModelChoice) -> Bool {
        grantedCount(for: model) == requiredCount(for: model)
    }

    func requiredCount(for model: SpeechModelChoice) -> Int {
        model == .apple ? 3 : 2
    }

    func grantedCount(for model: SpeechModelChoice) -> Int {
        var count = 0
        if microphone { count += 1 }
        if model == .apple, speech { count += 1 }
        if accessibility { count += 1 }
        return count
    }
}

@MainActor
final class Permissions: ObservableObject {
    static let shared = Permissions()

    @Published private(set) var snapshot = PermissionSnapshot(microphone: false, speech: false, accessibility: false)

    /// Не спамим Системные настройки при каждом нажатии ⌥.
    private var lastSettingsOpenAt: Date = .distantPast
    private var accessibilityPromptShown = false
    private var guidedToSettingsOnce = false

    private init() {
        refresh()
        NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
    }

    func refresh() {
        snapshot = PermissionSnapshot(
            microphone: Self.isMicrophoneAuthorized(),
            speech: SFSpeechRecognizer.authorizationStatus() == .authorized,
            accessibility: AXIsProcessTrusted()
        )
    }

    /// AVAudioEngine и System Settings опираются на recordPermission;
    /// AVCaptureDevice иногда остаётся «не выдан», хотя тумблер Микрофон включён.
    private static func isMicrophoneAuthorized() -> Bool {
        if #available(macOS 14.0, *) {
            if AVAudioApplication.shared.recordPermission == .granted {
                return true
            }
        }
        return AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
    }

    /// Вызов с ⌥ / диктовки: один раз открыть окно Dictr на разрешениях, без спама System Settings.
    func guideIfNeeded(for model: SpeechModelChoice) {
        refresh()
        guard !snapshot.isReady(for: model) else { return }
        if !guidedToSettingsOnce {
            guidedToSettingsOnce = true
            SettingsWindowController.shared.show(.dictation)
        }
    }

    func requestMicrophone() async -> Bool {
        if Self.isMicrophoneAuthorized() {
            refresh()
            return true
        }

        let granted: Bool
        if #available(macOS 14.0, *) {
            switch AVAudioApplication.shared.recordPermission {
            case .granted:
                granted = true
            case .denied:
                openMicrophoneSettings()
                granted = false
            case .undetermined:
                granted = await AVAudioApplication.requestRecordPermission()
                if !granted { openMicrophoneSettings() }
            @unknown default:
                granted = await AVAudioApplication.requestRecordPermission()
                if !granted { openMicrophoneSettings() }
            }
        } else {
            switch AVCaptureDevice.authorizationStatus(for: .audio) {
            case .authorized:
                granted = true
            case .notDetermined:
                granted = await AVCaptureDevice.requestAccess(for: .audio)
                if !granted { openMicrophoneSettings() }
            case .denied, .restricted:
                openMicrophoneSettings()
                granted = false
            @unknown default:
                openMicrophoneSettings()
                granted = false
            }
        }

        refresh()
        return granted
    }

    func requestSpeech() async -> Bool {
        let status = SFSpeechRecognizer.authorizationStatus()
        switch status {
        case .authorized:
            refresh()
            return true
        case .notDetermined:
            let granted = await withCheckedContinuation { continuation in
                SFSpeechRecognizer.requestAuthorization { status in
                    continuation.resume(returning: status == .authorized)
                }
            }
            refresh()
            if !granted { openSpeechSettings() }
            return granted
        case .denied, .restricted:
            openSpeechSettings()
            refresh()
            return false
        @unknown default:
            openSpeechSettings()
            refresh()
            return false
        }
    }

    func requestAccessibility() {
        refresh()
        if snapshot.accessibility { return }

        if !accessibilityPromptShown {
            accessibilityPromptShown = true
            let key = "AXTrustedCheckOptionPrompt" as CFString
            _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
            refresh()
            if snapshot.accessibility { return }
        }
        openAccessibilitySettings()
    }

    func openMicrophoneSettings() {
        openPrivacyPane("Privacy_Microphone")
    }

    func openSpeechSettings() {
        openPrivacyPane("Privacy_SpeechRecognition")
    }

    func openAccessibilitySettings() {
        openPrivacyPane("Privacy_Accessibility")
    }

    private func openPrivacyPane(_ anchor: String) {
        let now = Date()
        guard now.timeIntervalSince(lastSettingsOpenAt) > 8 else { return }
        lastSettingsOpenAt = now

        let candidates = [
            "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?\(anchor)",
            "x-apple.systempreferences:com.apple.preference.security?\(anchor)",
        ]
        for raw in candidates {
            if let url = URL(string: raw), NSWorkspace.shared.open(url) {
                return
            }
        }
    }

    func requestAll() async {
        if snapshot.microphone == false {
            _ = await requestMicrophone()
        }
        if snapshot.speech == false {
            _ = await requestSpeech()
        }
        if snapshot.accessibility == false {
            requestAccessibility()
        }
        refresh()
    }
}
