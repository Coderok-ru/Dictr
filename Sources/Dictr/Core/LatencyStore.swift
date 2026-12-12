import Foundation
import os

private let latencyLog = Logger(subsystem: "app.dictr", category: "latency")

struct LatencySample: Identifiable, Equatable, Sendable {
    let id: UUID
    let at: Date
    /// От отпускания ⌥ до конца ASR.
    var asrMs: Double
    /// Вставка текста.
    var pasteMs: Double
    /// AI-правка (если была).
    var cleanupMs: Double?
    /// Сумма asr + paste (+ cleanup если блокирующий).
    var totalMs: Double

    var summary: String {
        var parts = [
            String(format: "ASR %.0f мс", asrMs),
            String(format: "вставка %.0f мс", pasteMs),
        ]
        if let cleanupMs {
            parts.append(String(format: "AI %.0f мс", cleanupMs))
        }
        parts.append(String(format: "∑ %.0f мс", totalMs))
        return parts.joined(separator: " · ")
    }
}

/// Локальная телеметрия задержек последней диктовки (без сети).
@MainActor
final class LatencyStore: ObservableObject {
    static let shared = LatencyStore()
    static let limit = 10

    @Published private(set) var samples: [LatencySample] = []

    var latest: LatencySample? { samples.first }

    private init() {}

    func record(asrMs: Double, pasteMs: Double, cleanupMs: Double?) {
        let total = asrMs + pasteMs + (cleanupMs ?? 0)
        let sample = LatencySample(
            id: UUID(),
            at: Date(),
            asrMs: asrMs,
            pasteMs: pasteMs,
            cleanupMs: cleanupMs,
            totalMs: total
        )
        samples.insert(sample, at: 0)
        if samples.count > Self.limit {
            samples = Array(samples.prefix(Self.limit))
        }
        latencyLog.notice("latency \(sample.summary, privacy: .public)")
    }

    func attachCleanup(ms: Double) {
        guard var latest = samples.first else { return }
        latest.cleanupMs = ms
        latest.totalMs = latest.asrMs + latest.pasteMs + ms
        samples[0] = latest
        latencyLog.notice("latency+AI \(latest.summary, privacy: .public)")
    }
}
