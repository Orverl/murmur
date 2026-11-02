import Foundation
import Observation

struct MediaInfo: Equatable {
    var url: String
    var title: String
    var uploader: String?
    var duration: Double?
    var thumbnail: URL?
    var site: String?
    var isPlaylist: Bool
    var entryCount: Int
    var heights: [Int]   // available video heights, highest first
}

enum DownloadKind: String, Codable, CaseIterable { case video, audio }
enum AudioFormat: String, Codable, CaseIterable { case m4a, mp3 }

struct DownloadOptions: Codable, Hashable {
    var kind: DownloadKind = .video
    var maxHeight: Int = 0          // 0 = best available
    var audioFormat: AudioFormat = .m4a
    var subtitles = false
    var wholePlaylist = false
    var transcribe = false
}

enum DownloadStatus: String, Codable {
    case downloading, processing, done, failed, cancelled
    var isActive: Bool { self == .downloading || self == .processing }
}

struct DownloadJob: Codable, Identifiable, Hashable {
    let id: UUID
    var url: String
    var title: String
    var uploader: String?
    var thumbnail: URL?
    var duration: Double?
    var options: DownloadOptions
    var createdAt: Date
    var status: DownloadStatus = .downloading
    var progress: Double = 0
    var speed: String?
    var eta: String?
    var stage: String?
    var files: [String] = []
    var error: String?
}

enum Downloader {
    /// `yt-dlp -J`: title, channel, duration, thumbnail and formats, without downloading anything.
    static func info(for url: String) async throws -> MediaInfo {
        let result = try await ProcessRunner.collect(Tools.ytdlpURL,
            ["-J", "--flat-playlist", "--no-warnings", "--playlist-items", "1:200", url])
        guard result.status == 0,
              let json = try? JSONSerialization.jsonObject(with: Data(result.stdout.utf8)) as? [String: Any] else {
            throw DownloadError.ytdlp(lastError(result.stderr) ?? "Не удалось получить информацию по ссылке.")
        }
        let isPlaylist = (json["_type"] as? String) == "playlist"
        let entries = json["entries"] as? [[String: Any]] ?? []
        let formats = json["formats"] as? [[String: Any]] ?? []
        let heights = Set(formats.compactMap { f -> Int? in
            guard (f["vcodec"] as? String) != "none" else { return nil }
            return f["height"] as? Int
        })
        let thumb = (json["thumbnail"] as? String)
            ?? (json["thumbnails"] as? [[String: Any]])?.last?["url"] as? String
            ?? (entries.first?["thumbnails"] as? [[String: Any]])?.last?["url"] as? String
        return MediaInfo(
            url: url,
            title: json["title"] as? String ?? url,
            uploader: (json["uploader"] ?? json["channel"]) as? String,
            duration: json["duration"] as? Double,
            thumbnail: thumb.flatMap(URL.init(string:)),
            site: json["extractor_key"] as? String,
            isPlaylist: isPlaylist,
            entryCount: isPlaylist ? (json["playlist_count"] as? Int ?? entries.count) : 1,
            heights: heights.sorted(by: >)
        )
    }

    static func arguments(for job: DownloadJob, folder: URL) -> [String] {
        let ffmpeg = Tools.ffmpegURL
        let o = job.options
        var args = [
            "--newline", "--progress", "--no-warnings", "--no-mtime",
            "--progress-template", "download:MURMUR|%(progress._percent_str)s|%(progress._speed_str)s|%(progress._eta_str)s",
            "--print", "after_move:MURMURFILE|%(filepath)s",
            "-o", folder.appendingPathComponent("%(title).150B [%(id)s].%(ext)s").path,
            o.wholePlaylist ? "--yes-playlist" : "--no-playlist",
        ]
        if let ffmpeg { args += ["--ffmpeg-location", ffmpeg.path] }

        switch o.kind {
        case .video:
            let h = o.maxHeight > 0 ? "[height<=\(o.maxHeight)]" : ""
            if ffmpeg != nil {
                args += ["-f", "bv*\(h)[ext=mp4]+ba[ext=m4a]/bv*\(h)+ba/b\(h)", "--merge-output-format", "mp4"]
            } else {
                // Without ffmpeg separate streams can't be merged, so take the best single-file MP4.
                args += ["-f", "b\(h)[ext=mp4]/b\(h)"]
            }
        case .audio:
            if o.audioFormat == .mp3, ffmpeg != nil {
                args += ["-f", "ba/b", "-x", "--audio-format", "mp3", "--audio-quality", "0"]
            } else {
                args += ["-f", "ba[ext=m4a]/ba/b"]
                if ffmpeg != nil { args += ["-x", "--audio-format", "m4a"] }
            }
        }
        if ffmpeg != nil { args += ["--embed-metadata", "--embed-thumbnail"] }
        if o.subtitles {
            args += ["--write-subs", "--write-auto-subs", "--sub-langs", "ru.*,en.*,-live_chat"]
            if ffmpeg != nil { args += ["--convert-subs", "srt"] }
        }
        args.append(job.url)
        return args
    }

    static func lastError(_ text: String) -> String? {
        text.split(whereSeparator: \.isNewline)
            .last { $0.hasPrefix("ERROR:") }
            .map { String($0.dropFirst(6)).trimmingCharacters(in: .whitespaces) }
    }
}

enum DownloadError: LocalizedError {
    case ytdlp(String)
    var errorDescription: String? { if case .ytdlp(let m) = self { return m }; return nil }
}

/// Download queue and history (persisted to downloads.json).
@MainActor @Observable
final class DownloadStore {
    static let shared = DownloadStore()

    private(set) var jobs: [DownloadJob] = []
    @ObservationIgnored private var runners: [UUID: ProcessRunner] = [:]
    @ObservationIgnored private var cancelRequested = Set<UUID>()
    @ObservationIgnored private let fileURL = AppPaths.root.appendingPathComponent("downloads.json")

    var activeCount: Int { jobs.filter { $0.status.isActive }.count }

    static var folder: URL {
        if let path = UserDefaults.standard.string(forKey: Keys.downloadFolder), !path.isEmpty {
            return URL(fileURLWithPath: path, isDirectory: true)
        }
        return FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Murmur", isDirectory: true)
    }

    init() { load() }

    func start(_ info: MediaInfo, options: DownloadOptions) {
        let job = DownloadJob(id: UUID(), url: info.url, title: info.title, uploader: info.uploader,
                              thumbnail: info.thumbnail, duration: info.duration, options: options, createdAt: .now)
        jobs.insert(job, at: 0)
        run(job)
    }

    func retry(_ id: UUID) {
        guard let job = jobs.first(where: { $0.id == id }) else { return }
        cancelRequested.remove(id)
        update(id) { $0.status = .downloading; $0.progress = 0; $0.error = nil; $0.files = []; $0.stage = nil }
        run(job)
    }

    func cancel(_ id: UUID) {
        guard let runner = runners[id] else { return }
        cancelRequested.insert(id)
        runner.cancel()
    }

    func remove(_ id: UUID) {
        cancel(id)
        jobs.removeAll { $0.id == id }
        save()
    }

    func clearFinished() {
        jobs.removeAll { !$0.status.isActive }
        save()
    }

    private func run(_ job: DownloadJob) {
        let folder = Self.folder
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let runner = ProcessRunner(Tools.ytdlpURL, Downloader.arguments(for: job, folder: folder))
        runners[job.id] = runner
        let id = job.id
        var errors: [String] = []

        Task {
            let status = (try? await runner.run { line in
                DispatchQueue.main.async { MainActor.assumeIsolated {
                    DownloadStore.shared.handle(line, id: id, errors: &errors)
                } }
            }) ?? -1
            // Let queued line handlers land before the final state.
            await Task.yield()
            DispatchQueue.main.async { MainActor.assumeIsolated {
                DownloadStore.shared.finish(id, status: status, errors: errors)
            } }
        }
    }

    private func handle(_ line: String, id: UUID, errors: inout [String]) {
        if line.hasPrefix("MURMUR|") {
            let parts = line.split(separator: "|", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
            let percent = Double(parts[safe: 1]?.replacingOccurrences(of: "%", with: "") ?? "") ?? 0
            update(id) {
                $0.status = .downloading
                $0.progress = percent / 100
                $0.speed = parts[safe: 2].flatMap { $0 == "Unknown B/s" || $0 == "NA" ? nil : $0 }
                $0.eta = parts[safe: 3].flatMap { $0 == "Unknown" || $0 == "NA" ? nil : $0 }
                $0.stage = nil
            }
        } else if line.hasPrefix("MURMURFILE|") {
            let path = String(line.dropFirst("MURMURFILE|".count))
            update(id) { if !$0.files.contains(path) { $0.files.append(path) } }
        } else if line.hasPrefix("[Merger]") || line.hasPrefix("[ExtractAudio]") || line.hasPrefix("[EmbedThumbnail]")
                    || line.hasPrefix("[Metadata]") || line.hasPrefix("[VideoConvertor]") {
            let stage = line.hasPrefix("[Merger]") ? "Склейка видео и звука…"
                : line.hasPrefix("[ExtractAudio]") ? "Конвертация звука…" : "Обложка и метаданные…"
            update(id) { $0.status = .processing; $0.stage = stage }
        } else if line.hasPrefix("[download] Downloading item") {
            update(id) { $0.stage = line.replacingOccurrences(of: "[download] Downloading item", with: "Видео") }
        } else if line.hasPrefix("ERROR:") {
            errors.append(String(line.dropFirst(6)).trimmingCharacters(in: .whitespaces))
        }
    }

    private func finish(_ id: UUID, status: Int32, errors: [String]) {
        runners[id] = nil
        let cancelled = cancelRequested.remove(id) != nil
        guard let job = jobs.first(where: { $0.id == id }) else { return }
        if status == 0 || (!job.files.isEmpty && !cancelled) {
            update(id) { $0.status = .done; $0.progress = 1; $0.stage = nil; $0.speed = nil; $0.eta = nil }
            if job.options.transcribe {
                let urls = job.files.map(URL.init(fileURLWithPath:)).filter { !$0.pathExtension.lowercased().hasSuffix("srt") }
                Library.shared.add(urls, titles: urls.count == 1 && !job.options.wholePlaylist ? [job.title] : nil)
            }
        } else if cancelled {
            update(id) { $0.status = .cancelled; $0.stage = nil; $0.speed = nil; $0.eta = nil }
        } else {
            update(id) { $0.status = .failed; $0.error = errors.last ?? "yt-dlp завершился с ошибкой (\(status))" }
        }
        save()
    }

    private func update(_ id: UUID, _ change: (inout DownloadJob) -> Void) {
        guard let i = jobs.firstIndex(where: { $0.id == id }) else { return }
        change(&jobs[i])
    }

    private func save() {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        if let data = try? encoder.encode(jobs) { try? data.write(to: fileURL, options: .atomic) }
    }

    private func load() {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let data = try? Data(contentsOf: fileURL),
              let saved = try? decoder.decode([DownloadJob].self, from: data) else { return }
        jobs = saved.map { j in
            var j = j
            if j.status.isActive { j.status = .cancelled }
            return j
        }
    }
}

extension Array {
    subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil }
}
