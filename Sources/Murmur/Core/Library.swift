import AppKit
import Foundation
import Observation
import UserNotifications

/// All transcripts, persisted as one JSON file each, plus the processing queue (one file at a time).
@MainActor @Observable
final class Library {
    static let shared = Library()

    var transcripts: [Transcript] = []
    var selectedID: UUID? {
        didSet { if selectedID != nil { showDownloader = false; showRecorder = false } }
    }
    var showDownloader = false { didSet { if showDownloader { showRecorder = false } } }
    var showRecorder = false { didSet { if showRecorder { showDownloader = false } } }

    @ObservationIgnored private var queue: [UUID] = []
    @ObservationIgnored private var working = false
    @ObservationIgnored private let cancelFlags = CancelFlags()
    @ObservationIgnored private var aiTasks: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private var translateTasks: [UUID: Task<Void, Never>] = [:]

    init() { load() }

    func transcript(_ id: UUID) -> Transcript? {
        transcripts.first { $0.id == id }
    }

    func update(_ id: UUID, save shouldSave: Bool = false, _ change: (inout Transcript) -> Void) {
        guard let i = transcripts.firstIndex(where: { $0.id == id }) else { return }
        change(&transcripts[i])
        if shouldSave { save(transcripts[i]) }
    }

    // MARK: Queue

    func add(_ urls: [URL], titles: [String]? = nil, options: TranscriptOptions = .current()) {
        var firstID: UUID?
        for (i, url) in urls.enumerated() {
            let t = Transcript(
                id: UUID(),
                title: titles?[safe: i] ?? url.deletingPathExtension().lastPathComponent,
                sourcePath: url.path,
                createdAt: .now,
                options: options
            )
            transcripts.insert(t, at: 0)
            save(t)
            queue.append(t.id)
            firstID = firstID ?? t.id
        }
        if let firstID { selectedID = firstID }
        processNext()
    }

    func cancel(_ id: UUID) {
        cancelFlags.set(id)
        if let i = queue.firstIndex(of: id) {
            queue.remove(at: i)
            update(id, save: true) { $0.status = .cancelled }
        }
    }

    func retry(_ id: UUID, options: TranscriptOptions? = nil) {
        cancelFlags.clear(id)
        update(id, save: true) {
            $0.status = .queued
            $0.segments = []
            $0.progress = 0
            $0.errorMessage = nil
            $0.notice = nil
            if let options { $0.options = options }
        }
        queue.append(id)
        processNext()
    }

    // MARK: AI

    func analyze(_ id: UUID) {
        guard aiTasks[id] == nil, let t = transcript(id), !t.segments.isEmpty else { return }
        let model = AIEngine.shared.model
        update(id) { $0.analysisProgress = 0; $0.analysisError = nil }
        aiTasks[id] = Task {
            do {
                let result = try await Analyzer.analyze(t, model: model) { p in
                    DispatchQueue.main.async { MainActor.assumeIsolated { Library.shared.update(id) { $0.analysisProgress = p } } }
                }
                update(id, save: true) { $0.analysis = result; $0.analysisProgress = nil }
            } catch is CancellationError {
                update(id) { $0.analysisProgress = nil }
            } catch {
                update(id, save: true) { $0.analysisProgress = nil; $0.analysisError = error.localizedDescription }
            }
            aiTasks[id] = nil
        }
    }

    func cancelAnalysis(_ id: UUID) { aiTasks[id]?.cancel() }

    func translate(_ id: UUID, to language: String) {
        guard translateTasks[id] == nil, let t = transcript(id) else { return }
        let model = AIEngine.shared.model
        update(id) {
            $0.translationLanguage = language
            $0.translationProgress = 0
            for i in $0.segments.indices { $0.segments[i].translation = nil }
        }
        translateTasks[id] = Task {
            do {
                try await Translator.translate(t.segments, to: language, model: model) { batch, p in
                    DispatchQueue.main.async { MainActor.assumeIsolated {
                        Library.shared.update(id) {
                            for i in $0.segments.indices { if let tr = batch[$0.segments[i].id] { $0.segments[i].translation = tr } }
                            $0.translationProgress = p
                        }
                    } }
                }
                update(id, save: true) { $0.translationProgress = nil }
            } catch {
                update(id, save: true) {
                    $0.translationProgress = nil
                    if !(error is CancellationError) { $0.notice = "Перевод прерван: \(error.localizedDescription)" }
                }
            }
            translateTasks[id] = nil
        }
    }

    func cancelTranslation(_ id: UUID) { translateTasks[id]?.cancel() }

    func toggleFavorite(_ id: UUID) { update(id, save: true) { $0.favorite = !($0.favorite ?? false) } }

    func setAdsCut(_ id: UUID, _ cut: Bool) { update(id, save: true) { $0.adsCut = cut } }

    func dismissAd(_ id: UUID, at time: Double) {
        update(id, save: true) { $0.analysis?.ads.removeAll { time >= $0.start && time <= $0.end } }
    }

    func renameSpeaker(_ id: UUID, speaker: Int, to name: String) {
        update(id, save: true) {
            var names = $0.speakerNames ?? [:]
            names[String(speaker)] = name.trimmingCharacters(in: .whitespaces)
            $0.speakerNames = names
        }
    }

    func delete(_ id: UUID) {
        cancel(id)
        transcripts.removeAll { $0.id == id }
        try? FileManager.default.removeItem(at: fileURL(id))
        if selectedID == id { selectedID = nil }
    }

    private func processNext() {
        guard !working, !queue.isEmpty else { return }
        let id = queue.removeFirst()
        guard let t = transcript(id), t.status == .queued else { return processNext() }
        working = true
        Task {
            await run(t)
            working = false
            processNext()
        }
    }

    private func run(_ t: Transcript) async {
        let id = t.id
        update(id) { $0.status = .preparing; $0.startedAt = .now; $0.progress = 0 }

        guard let modelPath = ModelManager.shared.path(for: t.options.modelID) else {
            let name = ModelCatalog.model(t.options.modelID)?.name ?? t.options.modelID
            return fail(id, MurmurError.modelMissing(name))
        }
        let started = Date()
        do {
            let audio = try await AudioLoader.load(url: t.sourceURL)
            update(id) {
                $0.duration = audio.duration
                $0.hasVideo = audio.hasVideo
                $0.status = .transcribing
            }
            let flags = cancelFlags
            let options = t.options
            let result = try await Task.detached(priority: .userInitiated) {
                try WhisperEngine.shared.transcribe(
                    modelPath: modelPath,
                    samples: audio.samples,
                    options: options,
                    onProgress: { p in
                        DispatchQueue.main.async { MainActor.assumeIsolated {
                            Library.shared.update(id) { $0.progress = max($0.progress, p) }
                        } }
                    },
                    onSegment: { segment in
                        DispatchQueue.main.async { MainActor.assumeIsolated {
                            Library.shared.update(id) {
                                if $0.status == .transcribing, !segment.text.isEmpty { $0.segments.append(segment) }
                            }
                        } }
                    },
                    shouldCancel: { flags.isSet(id) }
                )
            }.value
            var segments = result.segments
            var notice: String?
            if options.diarize, !segments.isEmpty {
                update(id) { $0.status = .diarizing; $0.segments = segments; $0.progress = 0 }
                do {
                    let turns = try await Task.detached(priority: .userInitiated) {
                        try await SpeakerDiarizer.shared.diarize(samples: audio.samples, speakerCount: options.speakerCount) { p in
                            DispatchQueue.main.async { MainActor.assumeIsolated {
                                Library.shared.update(id) { $0.progress = max($0.progress, p) }
                            } }
                        }
                    }.value
                    if flags.isSet(id) { throw CancellationError() }
                    segments = SpeakerAssigner.assign(segments, turns: turns)
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    notice = "Не удалось разделить по спикерам: \(error.localizedDescription)"
                }
            }
            // Call recordings: the microphone track tells "me" apart from the other side.
            if let cur = transcript(id), let mic = cur.micTrackPath, let sys = cur.systemTrackPath {
                segments = await RecordingSpeakers.assign(segments, mic: URL(fileURLWithPath: mic), system: URL(fileURLWithPath: sys))
                update(id) { $0.speakerNames = ["0": "Я"] }
            } else if let cur = transcript(id), cur.micTrackPath != nil {
                segments = segments.map { var s = $0; s.speaker = 0; return s }
                update(id) { $0.speakerNames = ["0": "Я"] }
            }
            update(id, save: true) {
                $0.segments = segments
                $0.detectedLanguage = result.language
                $0.status = .done
                $0.progress = 1
                $0.notice = notice
                $0.processingTime = Date().timeIntervalSince(started)
            }
            announceDone(t.title)
            if UserDefaults.standard.object(forKey: Keys.autoAnalyze) as? Bool ?? true, AIEngine.shared.isReady {
                analyze(id)
            }
        } catch is CancellationError {
            update(id, save: true) { $0.status = .cancelled }
        } catch {
            fail(id, error)
        }
        cancelFlags.clear(id)
    }

    /// Optional sound and (when the window isn't in front) a system notification when a transcript is ready.
    private func announceDone(_ title: String) {
        let d = UserDefaults.standard
        if d.object(forKey: Keys.doneSound) as? Bool ?? true { NSSound(named: "Glass")?.play() }
        guard d.object(forKey: Keys.doneNotify) as? Bool ?? true, !NSApp.isActive else { return }
        let center = UNUserNotificationCenter.current()
        center.requestAuthorization(options: [.alert, .sound]) { granted, _ in
            guard granted else { return }
            let content = UNMutableNotificationContent()
            content.title = "Расшифровка готова"
            content.body = title
            center.add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
        }
    }

    private func fail(_ id: UUID, _ error: Error) {
        update(id, save: true) {
            $0.status = .failed
            $0.errorMessage = error.localizedDescription
        }
    }

    // MARK: Persistence

    private func fileURL(_ id: UUID) -> URL {
        AppPaths.transcripts.appendingPathComponent("\(id.uuidString).json")
    }

    func save(_ t: Transcript) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        if let data = try? encoder.encode(t) {
            try? data.write(to: fileURL(t.id), options: .atomic)
        }
    }

    private func load() {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let files = (try? FileManager.default.contentsOfDirectory(at: AppPaths.transcripts, includingPropertiesForKeys: nil)) ?? []
        transcripts = files
            .filter { $0.pathExtension == "json" }
            .compactMap { try? decoder.decode(Transcript.self, from: Data(contentsOf: $0)) }
            .map { t in
                var t = t
                // Anything still "in progress" was interrupted by quitting the app.
                if t.status.isActive {
                    t.status = .cancelled
                    t.segments = []
                }
                return t
            }
            .sorted { $0.createdAt > $1.createdAt }
    }
}

final class CancelFlags: @unchecked Sendable {
    private let lock = NSLock()
    private var ids = Set<UUID>()

    func set(_ id: UUID) { lock.withLock { _ = ids.insert(id) } }
    func clear(_ id: UUID) { lock.withLock { _ = ids.remove(id) } }
    func isSet(_ id: UUID) -> Bool { lock.withLock { ids.contains(id) } }
}
