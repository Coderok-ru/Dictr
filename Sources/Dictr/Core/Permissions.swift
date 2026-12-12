import AppKit
import ApplicationServices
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
        [microphone, model == .apple ? speech : false, accessibility].filter { $0 }.count
    }
}

@MainActor
final class Permissions: ObservableObject {
    static let shared = Permissions()

    @Published private(set) var snapshot = PermissionSnapshot(microphone: false, speech: false, accessibility: false)

    private init() {
        refresh()
    }

    func refresh() {
        snapshot = PermissionSnapshot(
            microphone: AVCaptureDevice.authorizationStatus(for: .audio) == .authorized,
            speech: SFSpeechRecognizer.authorizationStatus() == .authorized,
            accessibility: AXIsProcessTrusted()
        )
    }

    func requestMicrophone() async -> Bool {
        let granted = await AVCaptureDevice.requestAccess(for: .audio)
        refresh()
        return granted
    }

    func requestSpeech() async -> Bool {
        let granted = await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { status in
                continuation.resume(returning: status == .authorized)
            }
        }
        refresh()
        return granted
    }

    func requestAccessibility() {
        let key = "AXTrustedCheckOptionPrompt" as CFString
        _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
        refresh()
    }

    func openAccessibilitySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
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
