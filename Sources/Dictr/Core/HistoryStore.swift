import Foundation

struct DictationHistoryItem: Identifiable, Codable, Equatable, Sendable {
    let id: UUID
    let text: String
    let createdAt: Date
    let model: String

    init(text: String, model: String, createdAt: Date = Date()) {
        self.id = UUID()
        self.text = text
        self.createdAt = createdAt
        self.model = model
    }
}

/// Последние диктовки для панели меню.
@MainActor
final class HistoryStore: ObservableObject {
    static let shared = HistoryStore()
    static let limit = 20

    @Published private(set) var items: [DictationHistoryItem] = []

    private let defaults = UserDefaults.standard
    private let key = "dictationHistory.v1"

    private init() {
        if let data = defaults.data(forKey: key),
           let decoded = try? JSONDecoder().decode([DictationHistoryItem].self, from: data)
        {
            items = decoded
        }
    }

    func record(_ text: String, model: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        var next = items.filter { $0.text != trimmed }
        next.insert(DictationHistoryItem(text: trimmed, model: model), at: 0)
        if next.count > Self.limit {
            next = Array(next.prefix(Self.limit))
        }
        items = next
        persist()
    }

    func clear() {
        items = []
        persist()
    }

    var latest: DictationHistoryItem? { items.first }

    private func persist() {
        if let data = try? JSONEncoder().encode(items) {
            defaults.set(data, forKey: key)
        }
    }
}
