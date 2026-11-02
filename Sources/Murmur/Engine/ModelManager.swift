import Foundation
import Observation

struct WhisperModel: Identifiable, Hashable {
    let id: String
    let name: String
    let file: String
    let sizeMB: Int
    let speed: Int      // 1…5
    let quality: Int    // 1…5
    let note: String

    var url: URL { URL(string: "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/\(file)")! }
    var sizeText: String { sizeMB >= 1000 ? String(format: "%.1f ГБ", Double(sizeMB) / 1024) : "\(sizeMB) МБ" }
}

enum ModelCatalog {
    static let defaultID = "large-v3-turbo"

    static let all: [WhisperModel] = [
        .init(id: "tiny", name: "Tiny", file: "ggml-tiny.bin", sizeMB: 75, speed: 5, quality: 1,
              note: "Мгновенно, но часто ошибается"),
        .init(id: "base", name: "Base", file: "ggml-base.bin", sizeMB: 142, speed: 5, quality: 2,
              note: "Для черновиков и чистого звука"),
        .init(id: "small", name: "Small", file: "ggml-small.bin", sizeMB: 466, speed: 4, quality: 3,
              note: "Хороший баланс для слабых Маков"),
        .init(id: "large-v3-turbo-q5", name: "Large v3 Turbo (сжатая)", file: "ggml-large-v3-turbo-q5_0.bin", sizeMB: 547,
              speed: 4, quality: 4, note: "Почти как Turbo, в 3 раза меньше"),
        .init(id: "large-v3-turbo", name: "Large v3 Turbo", file: "ggml-large-v3-turbo.bin", sizeMB: 1550,
              speed: 4, quality: 5, note: "Рекомендуется — быстро и точно"),
        .init(id: "large-v3", name: "Large v3", file: "ggml-large-v3.bin", sizeMB: 2950, speed: 2, quality: 5,
              note: "Максимальная точность, медленнее"),
    ]

    static func model(_ id: String) -> WhisperModel? { all.first { $0.id == id } }
}

@MainActor @Observable
final class ModelManager {
    static let shared = ModelManager()

    private(set) var installed: [String: URL] = [:]
    private(set) var downloads: [String: Double] = [:]
    var lastError: String?

    @ObservationIgnored private var tasks: [String: URLSessionDownloadTask] = [:]
    @ObservationIgnored private var sessions: [String: URLSession] = [:]

    init() { refresh() }

    func refresh() {
        var found: [String: URL] = [:]
        for model in ModelCatalog.all {
            for dir in [AppPaths.models, AppPaths.legacyModels] {
                let url = dir.appendingPathComponent(model.file)
                if FileManager.default.fileExists(atPath: url.path) { found[model.id] = url; break }
            }
        }
        installed = found
    }

    func path(for id: String) -> String? { installed[id]?.path }

    func isDeletable(_ id: String) -> Bool {
        installed[id]?.deletingLastPathComponent().standardizedFileURL == AppPaths.models.standardizedFileURL
    }

    func download(_ model: WhisperModel) {
        guard tasks[model.id] == nil else { return }
        lastError = nil
        downloads[model.id] = 0
        let delegate = DownloadDelegate(
            destination: AppPaths.models.appendingPathComponent(model.file),
            onProgress: { [weak self] p in
                DispatchQueue.main.async { MainActor.assumeIsolated { self?.downloads[model.id] = p } }
            },
            onFinish: { [weak self] error in
                DispatchQueue.main.async { MainActor.assumeIsolated {
                    guard let self else { return }
                    self.downloads[model.id] = nil
                    self.tasks[model.id] = nil
                    self.sessions[model.id]?.finishTasksAndInvalidate()
                    self.sessions[model.id] = nil
                    if let error, (error as NSError).code != NSURLErrorCancelled {
                        self.lastError = "Не удалось скачать \(model.name): \(error.localizedDescription)"
                    }
                    self.refresh()
                } }
            }
        )
        let session = URLSession(configuration: .default, delegate: delegate, delegateQueue: nil)
        let task = session.downloadTask(with: model.url)
        sessions[model.id] = session
        tasks[model.id] = task
        task.resume()
    }

    func cancelDownload(_ id: String) {
        tasks[id]?.cancel()
    }

    func delete(_ id: String) {
        guard isDeletable(id), let url = installed[id] else { return }
        try? FileManager.default.removeItem(at: url)
        refresh()
    }
}

private final class DownloadDelegate: NSObject, URLSessionDownloadDelegate {
    let destination: URL
    let onProgress: (Double) -> Void
    let onFinish: (Error?) -> Void
    private var moveError: Error?

    init(destination: URL, onProgress: @escaping (Double) -> Void, onFinish: @escaping (Error?) -> Void) {
        self.destination = destination
        self.onProgress = onProgress
        self.onFinish = onFinish
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData _: Int64,
                    totalBytesWritten written: Int64, totalBytesExpectedToWrite expected: Int64) {
        if expected > 0 { onProgress(Double(written) / Double(expected)) }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        if let http = downloadTask.response as? HTTPURLResponse, http.statusCode != 200 {
            moveError = URLError(.badServerResponse)
            return
        }
        do {
            try? FileManager.default.removeItem(at: destination)
            try FileManager.default.moveItem(at: location, to: destination)
        } catch {
            moveError = error
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        onFinish(error ?? moveError)
    }
}
