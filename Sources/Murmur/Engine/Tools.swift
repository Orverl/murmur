import CryptoKit
import Foundation
import Observation

/// Manages the external yt-dlp binary (official standalone build, checksum-verified) and finds ffmpeg.
@MainActor @Observable
final class Tools {
    static let shared = Tools()

    static let ytdlpURL = AppPaths.tools.appendingPathComponent("yt-dlp")
    private static let releaseBase = "https://github.com/yt-dlp/yt-dlp/releases/latest/download/"

    private(set) var ytdlpVersion: String?
    private(set) var installing = false
    private(set) var installProgress: Double = 0
    var installError: String?

    var ytdlpInstalled: Bool { FileManager.default.isExecutableFile(atPath: Self.ytdlpURL.path) }

    nonisolated static var ffmpegURL: URL? {
        ["/opt/homebrew/bin/ffmpeg", "/usr/local/bin/ffmpeg", "/usr/bin/ffmpeg"]
            .map(URL.init(fileURLWithPath:))
            .first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    init() {
        Task { await refreshVersion() }
    }

    func refreshVersion() async {
        guard ytdlpInstalled else { ytdlpVersion = nil; return }
        let result = try? await ProcessRunner.collect(Self.ytdlpURL, ["--version"])
        ytdlpVersion = result.flatMap { $0.status == 0 ? $0.stdout.trimmingCharacters(in: .whitespacesAndNewlines) : nil }
    }

    /// Downloads (or re-downloads, to update) the official macOS build and checks it against the release's SHA2-256SUMS.
    func install() async {
        guard !installing else { return }
        installing = true
        installProgress = 0
        installError = nil
        defer { installing = false }
        do {
            let (sumsData, _) = try await URLSession.shared.data(from: URL(string: Self.releaseBase + "SHA2-256SUMS")!)
            let sums = String(decoding: sumsData, as: UTF8.self)
            guard let expected = sums.split(separator: "\n")
                .first(where: { $0.hasSuffix(" yt-dlp_macos") })?
                .split(separator: " ").first.map(String.init) else {
                throw ToolError.checksumMissing
            }

            let temp = try await download(URL(string: Self.releaseBase + "yt-dlp_macos")!)
            let digest = SHA256.hash(data: try Data(contentsOf: temp, options: .mappedIfSafe))
                .map { String(format: "%02x", $0) }.joined()
            guard digest == expected.lowercased() else {
                try? FileManager.default.removeItem(at: temp)
                throw ToolError.checksumMismatch
            }
            try? FileManager.default.removeItem(at: Self.ytdlpURL)
            try FileManager.default.moveItem(at: temp, to: Self.ytdlpURL)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: Self.ytdlpURL.path)
            await refreshVersion()
        } catch {
            installError = error.localizedDescription
        }
    }

    private func download(_ url: URL) async throws -> URL {
        try await withCheckedThrowingContinuation { cont in
            let delegate = ToolDownloadDelegate(
                onProgress: { p in DispatchQueue.main.async { MainActor.assumeIsolated { Tools.shared.installProgress = p } } },
                onFinish: { cont.resume(with: $0) })
            let session = URLSession(configuration: .default, delegate: delegate, delegateQueue: nil)
            session.downloadTask(with: url).resume()
            session.finishTasksAndInvalidate()
        }
    }
}

enum ToolError: LocalizedError {
    case checksumMissing, checksumMismatch

    var errorDescription: String? {
        switch self {
        case .checksumMissing: "Не удалось получить контрольную сумму релиза yt-dlp."
        case .checksumMismatch: "Контрольная сумма yt-dlp не совпала — файл не установлен."
        }
    }
}

private final class ToolDownloadDelegate: NSObject, URLSessionDownloadDelegate {
    let onProgress: (Double) -> Void
    let onFinish: (Result<URL, Error>) -> Void
    private var result: Result<URL, Error>?

    init(onProgress: @escaping (Double) -> Void, onFinish: @escaping (Result<URL, Error>) -> Void) {
        self.onProgress = onProgress
        self.onFinish = onFinish
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData _: Int64,
                    totalBytesWritten written: Int64, totalBytesExpectedToWrite expected: Int64) {
        if expected > 0 { onProgress(Double(written) / Double(expected)) }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        let keep = AppPaths.tools.appendingPathComponent("yt-dlp.download")
        try? FileManager.default.removeItem(at: keep)
        do {
            try FileManager.default.moveItem(at: location, to: keep)
            result = .success(keep)
        } catch {
            result = .failure(error)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        onFinish(error.map { .failure($0) } ?? result ?? .failure(URLError(.unknown)))
    }
}

/// Runs a command-line tool, streaming its output line by line.
final class ProcessRunner: @unchecked Sendable {
    let process = Process()
    private let lock = NSLock()
    private var buffer = Data()

    init(_ executable: URL, _ arguments: [String]) {
        process.executableURL = executable
        process.arguments = arguments
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = "/opt/homebrew/bin:/usr/local/bin:" + (env["PATH"] ?? "/usr/bin:/bin")
        env["PYTHONUNBUFFERED"] = "1"
        process.environment = env
    }

    /// stdout and stderr merged; `\r` and `\n` both end a line, since progress output rewrites the same line.
    func run(onLine: @escaping (String) -> Void) async throws -> Int32 {
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        let handle = pipe.fileHandleForReading
        handle.readabilityHandler = { [weak self] h in
            let data = h.availableData
            guard let self, !data.isEmpty else { return }
            self.consume(data, onLine: onLine)
        }
        return try await withCheckedThrowingContinuation { cont in
            process.terminationHandler = { [weak self] p in
                handle.readabilityHandler = nil
                let rest = handle.readDataToEndOfFile()
                self?.consume(rest + Data([0x0A]), onLine: onLine)
                cont.resume(returning: p.terminationStatus)
            }
            do { try process.run() } catch { cont.resume(throwing: error) }
        }
    }

    private func consume(_ data: Data, onLine: (String) -> Void) {
        let lines: [String] = lock.withLock {
            buffer.append(data)
            var out: [String] = []
            while let i = buffer.firstIndex(where: { $0 == 0x0A || $0 == 0x0D }) {
                let line = String(decoding: buffer[buffer.startIndex..<i], as: UTF8.self)
                buffer.removeSubrange(buffer.startIndex...i)
                if !line.isEmpty { out.append(line) }
            }
            return out
        }
        lines.forEach(onLine)
    }

    /// Asks the tool to stop (SIGINT lets yt-dlp clean up its partial files), then kills it if it lingers.
    func cancel() {
        guard process.isRunning else { return }
        process.interrupt()
        DispatchQueue.global().asyncAfter(deadline: .now() + 3) { [process] in
            if process.isRunning { process.terminate() }
        }
    }

    struct Collected { var status: Int32; var stdout: String; var stderr: String }

    static func collect(_ executable: URL, _ arguments: [String]) async throws -> Collected {
        let runner = ProcessRunner(executable, arguments)
        let out = Pipe(), err = Pipe()
        runner.process.standardOutput = out
        runner.process.standardError = err
        return try await withCheckedThrowingContinuation { cont in
            // Read on background threads so a large JSON reply can't fill the pipe and stall the process.
            var outData = Data(), errData = Data()
            let group = DispatchGroup()
            group.enter(); DispatchQueue.global().async { outData = out.fileHandleForReading.readDataToEndOfFile(); group.leave() }
            group.enter(); DispatchQueue.global().async { errData = err.fileHandleForReading.readDataToEndOfFile(); group.leave() }
            runner.process.terminationHandler = { p in
                group.notify(queue: .global()) {
                    cont.resume(returning: Collected(status: p.terminationStatus,
                                                     stdout: String(decoding: outData, as: UTF8.self),
                                                     stderr: String(decoding: errData, as: UTF8.self)))
                }
            }
            do { try runner.process.run() } catch { cont.resume(throwing: error) }
        }
    }
}
