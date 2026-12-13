import Foundation

public enum CleanupClientError: LocalizedError, Sendable {
    case invalidURL
    case httpStatus(Int, String)
    case emptyResponse
    case decoding
    case cancelled

    public var errorDescription: String? {
        switch self {
        case .invalidURL: return "Некорректный Base URL"
        case .httpStatus(let code, let body): return "HTTP \(code): \(body.prefix(160))"
        case .emptyResponse: return "Пустой ответ модели"
        case .decoding: return "Не удалось разобрать ответ модели"
        case .cancelled: return "Отменено"
        }
    }
}

/// OpenAI-compatible `POST {base}/chat/completions`.
public struct CleanupClient: Sendable {
    public var baseURL: String
    public var apiKey: String
    public var model: String
    public var timeout: TimeInterval
    public var usePrediction: Bool

    public init(
        baseURL: String,
        apiKey: String,
        model: String,
        timeout: TimeInterval = DictationCleanup.cloudTimeout,
        usePrediction: Bool = true
    ) {
        self.baseURL = baseURL
        self.apiKey = apiKey
        self.model = model
        self.timeout = timeout
        self.usePrediction = usePrediction
    }

    /// Короткий запрос, чтобы проверить URL, ключ и модель из настроек.
    public func testConnection() async throws {
        let reply = try await complete(
            system: "You only reply with the single word OK.",
            user: "ping",
            prediction: nil
        )
        let normalized = reply.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard normalized.contains("OK") || !reply.isEmpty else {
            throw CleanupClientError.emptyResponse
        }
    }

    public func complete(system: String, user: String, prediction: String? = nil) async throws -> String {
        let root = baseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard let url = URL(string: root + "/chat/completions") else {
            throw CleanupClientError.invalidURL
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = timeout
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if !apiKey.isEmpty {
            request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        }
        request.setValue("Dictr", forHTTPHeaderField: "X-Title")
        request.setValue("https://github.com/dictr/dictr", forHTTPHeaderField: "HTTP-Referer")

        var body: [String: Any] = [
            "model": model,
            "temperature": 0,
            "max_tokens": DictationCleanup.maxTokens(for: user),
            "messages": [
                ["role": "system", "content": system],
                ["role": "user", "content": user],
            ],
        ]
        if usePrediction, let prediction, !prediction.isEmpty {
            body["prediction"] = ["type": "content", "content": prediction]
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, response) = try await URLSession.shared.data(for: request)
        if Task.isCancelled { throw CleanupClientError.cancelled }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            let text = String(data: data, encoding: .utf8) ?? ""
            throw CleanupClientError.httpStatus(status, text)
        }
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let choices = json["choices"] as? [[String: Any]],
              let first = choices.first
        else { throw CleanupClientError.decoding }

        if let message = first["message"] as? [String: Any],
           let content = message["content"] as? String
        {
            let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { throw CleanupClientError.emptyResponse }
            return trimmed
        }
        if let text = first["text"] as? String {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { throw CleanupClientError.emptyResponse }
            return trimmed
        }
        throw CleanupClientError.decoding
    }
}
