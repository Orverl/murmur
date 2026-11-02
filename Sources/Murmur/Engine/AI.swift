import Foundation
import Observation

/// Local language model, run through Ollama. The app starts the server itself, downloads the model with
/// in-app progress and shuts the server down on quit — the user never touches a terminal.
@MainActor @Observable
final class AIEngine {
    static let shared = AIEngine()

    enum State: Equatable {
        case checking
        case notInstalled          // no ollama binary on this Mac
        case needsModel            // server up, model missing
        case downloading(Double)
        case ready
        case failed(String)
    }

    static let recommendedModels: [(id: String, name: String, size: String, note: String)] = [
        ("qwen3:8b", "Qwen3 8B", "5,2 ГБ", "Рекомендуется: хорошо понимает русский"),
        ("qwen3:4b", "Qwen3 4B", "2,6 ГБ", "Быстрее и легче, чуть проще ответы"),
        ("qwen3:14b", "Qwen3 14B", "9,3 ГБ", "Умнее, но для Маков с 24+ ГБ памяти"),
    ]

    private(set) var state: State = .checking
    private(set) var installedModels: [String] = []
    @ObservationIgnored private var server: Process?

    var model: String {
        get { UserDefaults.standard.string(forKey: Keys.ollamaModel).flatMap { $0.isEmpty ? nil : $0 } ?? "qwen3:8b" }
        set { UserDefaults.standard.set(newValue, forKey: Keys.ollamaModel); Task { await prepare() } }
    }

    var isReady: Bool { state == .ready }

    nonisolated static var baseURL: URL {
        URL(string: UserDefaults.standard.string(forKey: Keys.ollamaURL) ?? "") ?? URL(string: "http://127.0.0.1:11434")!
    }

    nonisolated static var binary: URL? {
        ["/opt/homebrew/bin/ollama", "/usr/local/bin/ollama", "/Applications/Ollama.app/Contents/Resources/ollama"]
            .map(URL.init(fileURLWithPath:))
            .first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    init() { Task { await prepare() } }

    /// Makes sure the server is up and checks whether the chosen model is installed.
    func prepare() async {
        if case .downloading = state { return }
        state = .checking
        if await ping() == nil {
            guard let binary = Self.binary else { state = .notInstalled; return }
            startServer(binary)
            for _ in 0..<40 {
                try? await Task.sleep(for: .milliseconds(250))
                if await ping() != nil { break }
            }
        }
        guard let models = await ping() else {
            state = .failed("Не удалось запустить локальный ИИ-сервер.")
            return
        }
        installedModels = models
        state = models.contains(where: { $0 == model || $0 == model + ":latest" }) ? .ready : .needsModel
    }

    private func startServer(_ binary: URL) {
        let p = Process()
        p.executableURL = binary
        p.arguments = ["serve"]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try? p.run()
        server = p
    }

    /// Stops the server only if this app started it.
    func shutdown() {
        server?.terminate()
        server = nil
    }

    private func ping() async -> [String]? {
        var request = URLRequest(url: Self.baseURL.appendingPathComponent("api/tags"))
        request.timeoutInterval = 2
        guard let (data, _) = try? await URLSession.shared.data(for: request) else { return nil }
        struct Tags: Decodable { struct M: Decodable { let name: String }; let models: [M] }
        return (try? JSONDecoder().decode(Tags.self, from: data))?.models.map(\.name) ?? []
    }

    func downloadModel() async {
        state = .downloading(0)
        do {
            var request = URLRequest(url: Self.baseURL.appendingPathComponent("api/pull"))
            request.httpMethod = "POST"
            request.httpBody = try JSONSerialization.data(withJSONObject: ["model": model, "stream": true])
            request.timeoutInterval = 3600
            let (bytes, _) = try await URLSession.shared.bytes(for: request)
            struct Chunk: Decodable { let status: String?; let completed: Double?; let total: Double?; let error: String? }
            for try await line in bytes.lines {
                guard let c = try? JSONDecoder().decode(Chunk.self, from: Data(line.utf8)) else { continue }
                if let e = c.error { throw NSError(domain: "AI", code: 1, userInfo: [NSLocalizedDescriptionKey: e]) }
                if let done = c.completed, let total = c.total, total > 0 { state = .downloading(done / total) }
            }
            state = .checking
            await prepare()
        } catch {
            state = .failed("Не удалось скачать модель: \(error.localizedDescription)")
        }
    }

    // MARK: Requests

    struct Message: Encodable { let role: String; let content: String }

    /// One full reply. With `schema`, Ollama constrains the output to that JSON schema.
    nonisolated static func complete(model: String, system: String, user: String,
                                     schema: [String: Any]? = nil, temperature: Double = 0.2) async throws -> String {
        var body: [String: Any] = [
            "model": model,
            "stream": false,
            "think": false,
            "keep_alive": "10m",
            "options": ["num_ctx": 8192, "temperature": temperature],
            "messages": [["role": "system", "content": system], ["role": "user", "content": user]],
        ]
        if let schema { body["format"] = schema }
        var request = URLRequest(url: baseURL.appendingPathComponent("api/chat"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        request.timeoutInterval = 900
        let (data, response) = try await URLSession.shared.data(for: request)
        struct Reply: Decodable { struct M: Decodable { let content: String }; let message: M?; let error: String? }
        let reply = try JSONDecoder().decode(Reply.self, from: data)
        if let e = reply.error { throw NSError(domain: "AI", code: 2, userInfo: [NSLocalizedDescriptionKey: e]) }
        guard (response as? HTTPURLResponse)?.statusCode == 200, let content = reply.message?.content else {
            throw URLError(.badServerResponse)
        }
        return stripThinking(content)
    }

    /// Decodes a schema-constrained reply into `T`.
    nonisolated static func json<T: Decodable>(_ type: T.Type, model: String, system: String, user: String,
                                               schema: [String: Any]) async throws -> T {
        let text = try await complete(model: model, system: system, user: user, schema: schema)
        return try JSONDecoder().decode(T.self, from: Data(text.utf8))
    }

    /// Streams a chat reply piece by piece.
    nonisolated static func stream(model: String, messages: [Message]) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let body: [String: Any] = [
                        "model": model, "stream": true, "think": false, "keep_alive": "10m",
                        "options": ["num_ctx": 8192, "temperature": 0.3],
                        "messages": messages.map { ["role": $0.role, "content": $0.content] },
                    ]
                    var request = URLRequest(url: baseURL.appendingPathComponent("api/chat"))
                    request.httpMethod = "POST"
                    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                    request.httpBody = try JSONSerialization.data(withJSONObject: body)
                    request.timeoutInterval = 600
                    let (bytes, _) = try await URLSession.shared.bytes(for: request)
                    struct Chunk: Decodable { struct M: Decodable { let content: String? }; let message: M?; let error: String? }
                    for try await line in bytes.lines {
                        guard let c = try? JSONDecoder().decode(Chunk.self, from: Data(line.utf8)) else { continue }
                        if let e = c.error { throw NSError(domain: "AI", code: 3, userInfo: [NSLocalizedDescriptionKey: e]) }
                        if let piece = c.message?.content, !piece.isEmpty { continuation.yield(piece) }
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    nonisolated static func stripThinking(_ text: String) -> String {
        var out = text
        while let open = out.range(of: "<think>") {
            let close = out.range(of: "</think>", range: open.upperBound..<out.endIndex)
            out.removeSubrange(open.lowerBound..<(close?.upperBound ?? out.endIndex))
        }
        return out.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
