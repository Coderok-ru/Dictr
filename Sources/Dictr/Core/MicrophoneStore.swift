import AVFoundation
import Foundation

struct MicrophoneDevice: Identifiable, Equatable, Sendable {
    let id: String
    let name: String
}

/// Список входных устройств и предпочтительный UID (пусто = системный по умолчанию).
@MainActor
final class MicrophoneStore: ObservableObject {
    static let shared = MicrophoneStore()

    @Published private(set) var devices: [MicrophoneDevice] = []
    @Published var preferredID: String {
        didSet { UserDefaults.standard.set(preferredID, forKey: "microphoneDeviceID") }
    }

    private init() {
        preferredID = UserDefaults.standard.string(forKey: "microphoneDeviceID") ?? ""
        refresh()
    }

    func refresh() {
        let session = AVCaptureDevice.DiscoverySession(
            deviceTypes: [.microphone, .external],
            mediaType: .audio,
            position: .unspecified
        )
        var listed = session.devices.map { MicrophoneDevice(id: $0.uniqueID, name: $0.localizedName) }
        if listed.isEmpty {
            listed = [MicrophoneDevice(id: "", name: "Системный по умолчанию")]
        } else {
            listed.insert(MicrophoneDevice(id: "", name: "Системный по умолчанию"), at: 0)
        }
        devices = listed
        if !preferredID.isEmpty, !listed.contains(where: { $0.id == preferredID }) {
            preferredID = ""
        }
    }

    var preferredTitle: String {
        devices.first(where: { $0.id == preferredID })?.name ?? "Системный по умолчанию"
    }
}
