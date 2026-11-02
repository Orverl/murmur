import Foundation

struct Word: Codable, Hashable {
    var text: String   // keeps Whisper's leading space, so joining words restores the sentence
    var start: Double
    var end: Double
}

struct Segment: Codable, Hashable, Identifiable {
    var id = UUID()
    var start: Double
    var end: Double
    var text: String
    var words: [Word]?
    var speaker: Int?
    var translation: String?
}

struct Chapter: Codable, Hashable { var start: Double; var title: String }

struct AdRange: Codable, Hashable {
    var start: Double
    var end: Double
    var reason: String
    var source: String   // "ai" or "sponsorblock"
}

struct Highlight: Codable, Hashable, Identifiable {
    var id = UUID()
    var start: Double
    var end: Double
    var title: String
    var hook: String
    var score: Int
}

struct Analysis: Codable, Hashable {
    var summary = ""
    var keyPoints: [String] = []
    var actionItems: [String] = []
    var chapters: [Chapter] = []
    var ads: [AdRange] = []
    var highlights: [Highlight] = []
}

enum TranscriptStatus: String, Codable {
    case queued, preparing, transcribing, diarizing, done, failed, cancelled

    var isActive: Bool { [.queued, .preparing, .transcribing, .diarizing].contains(self) }
}

struct TranscriptOptions: Codable, Hashable {
    var modelID: String
    var language: String      // "auto" or ISO code
    var translate: Bool
    var highAccuracy: Bool
    var prompt: String
    var diarize: Bool
    var speakerCount: Int     // 0 = detect automatically

    static func current() -> TranscriptOptions {
        let d = UserDefaults.standard
        return TranscriptOptions(
            modelID: d.string(forKey: Keys.modelID) ?? ModelCatalog.defaultID,
            language: d.string(forKey: Keys.language) ?? "auto",
            translate: d.bool(forKey: Keys.translate),
            highAccuracy: d.bool(forKey: Keys.highAccuracy),
            prompt: d.string(forKey: Keys.prompt) ?? "",
            diarize: d.object(forKey: Keys.diarize) as? Bool ?? true,
            speakerCount: d.integer(forKey: Keys.speakerCount)
        )
    }
}

extension TranscriptOptions {
    // Older saved transcripts predate some fields, so every key falls back to a default.
    init(from decoder: Decoder) throws {
        enum K: String, CodingKey { case modelID, language, translate, highAccuracy, prompt, diarize, speakerCount }
        let c = try decoder.container(keyedBy: K.self)
        modelID = try c.decodeIfPresent(String.self, forKey: .modelID) ?? ModelCatalog.defaultID
        language = try c.decodeIfPresent(String.self, forKey: .language) ?? "auto"
        translate = try c.decodeIfPresent(Bool.self, forKey: .translate) ?? false
        highAccuracy = try c.decodeIfPresent(Bool.self, forKey: .highAccuracy) ?? false
        prompt = try c.decodeIfPresent(String.self, forKey: .prompt) ?? ""
        diarize = try c.decodeIfPresent(Bool.self, forKey: .diarize) ?? false
        speakerCount = try c.decodeIfPresent(Int.self, forKey: .speakerCount) ?? 0
    }
}

struct Transcript: Codable, Identifiable, Hashable {
    let id: UUID
    var title: String
    var sourcePath: String
    var createdAt: Date
    var options: TranscriptOptions
    var status: TranscriptStatus = .queued
    var progress: Double = 0
    var startedAt: Date?
    var processingTime: Double?
    var duration: Double?
    var hasVideo = false
    var detectedLanguage: String?
    var errorMessage: String?
    var segments: [Segment] = []
    var summary: String?
    var speakerNames: [String: String]?
    var notice: String?
    var analysis: Analysis?
    var analysisProgress: Double?          // non-nil while the AI is working on it
    var analysisError: String?
    var adsCut: Bool { get { adsCutStored ?? false } set { adsCutStored = newValue } }
    var adsCutStored: Bool?
    var translationLanguage: String?
    var translationProgress: Double?
    var favorite: Bool?
    var micTrackPath: String?              // set for call recordings: lets "me" be told apart from the others
    var systemTrackPath: String?

    enum Kind: String, CaseIterable {
        case call, video, audio
        var icon: String {
            switch self {
            case .call: "phone.fill"
            case .video: "film"
            case .audio: "waveform"
            }
        }
        var title: String {
            switch self {
            case .call: "Созвоны"
            case .video: "Видео"
            case .audio: "Аудио"
            }
        }
    }

    var kind: Kind { micTrackPath != nil || systemTrackPath != nil ? .call : hasVideo ? .video : .audio }
    var isFavorite: Bool { favorite ?? false }

    var sourceURL: URL { URL(fileURLWithPath: sourcePath) }
    var sourceExists: Bool { FileManager.default.fileExists(atPath: sourcePath) }
    var plainText: String { segments.map(\.text).joined(separator: " ") }

    var speakers: [Int] { Array(Set(segments.compactMap(\.speaker))).sorted() }

    func isAd(_ s: Segment) -> Bool {
        guard let ads = analysis?.ads, !ads.isEmpty else { return false }
        let mid = (s.start + s.end) / 2
        return ads.contains { mid >= $0.start && mid <= $0.end }
    }

    /// Segments to show and export: ad segments drop out once the user chose to cut them.
    var visibleSegments: [Segment] { adsCut ? segments.filter { !isAd($0) } : segments }
    var hasSpeakers: Bool { speakers.count > 1 }

    func speakerName(_ index: Int) -> String {
        speakerNames?[String(index)].flatMap { $0.isEmpty ? nil : $0 } ?? "Спикер \(index + 1)"
    }

    /// Consecutive segments of the same speaker merged into turns.
    var turns: [(speaker: Int?, segments: [Segment])] {
        var result: [(speaker: Int?, segments: [Segment])] = []
        for s in visibleSegments {
            if let last = result.last, last.speaker == s.speaker, hasSpeakers {
                result[result.count - 1].segments.append(s)
            } else {
                result.append((s.speaker, [s]))
            }
        }
        return result
    }

    /// "Имя: реплика" per turn when speakers are known, plain text otherwise. Used for copy and for the AI assistant.
    var dialogText: String {
        guard hasSpeakers else { return plainText }
        return turns.map { turn in
            let text = turn.segments.map(\.text).joined(separator: " ")
            return turn.speaker.map { "\(speakerName($0)): \(text)" } ?? text
        }.joined(separator: "\n\n")
    }

    /// How many times faster than real time the transcription ran.
    var speedFactor: Double? {
        guard let duration, let processingTime, processingTime > 0 else { return nil }
        return duration / processingTime
    }
}

enum Keys {
    static let modelID = "modelID"
    static let language = "language"
    static let translate = "translate"
    static let highAccuracy = "highAccuracy"
    static let prompt = "prompt"
    static let ollamaURL = "ollamaURL"
    static let ollamaModel = "ollamaModel"
    static let textSize = "textSize"
    static let diarize = "diarize"
    static let speakerCount = "speakerCount"
    static let downloadFolder = "downloadFolder"
    static let autoAnalyze = "autoAnalyze"
    static let appearance = "appearance"
    static let accent = "accent"
    static let openTab = "openTab"
    static let followPlayback = "followPlayback"
    static let doneSound = "doneSound"
    static let doneNotify = "doneNotify"
    static let menuBar = "menuBar"
}

enum MurmurError: LocalizedError {
    case noAudioTrack
    case audioReadFailed(String)
    case modelMissing(String)
    case modelLoadFailed
    case transcriptionFailed(Int)

    var errorDescription: String? {
        switch self {
        case .noAudioTrack: "В файле нет звуковой дорожки."
        case .audioReadFailed(let why): "Не удалось прочитать звук: \(why)"
        case .modelMissing(let name): "Модель «\(name)» не скачана. Откройте Настройки → Модели."
        case .modelLoadFailed: "Не удалось загрузить модель. Возможно, файл повреждён — скачайте её заново."
        case .transcriptionFailed(let code): "Ошибка распознавания (код \(code))."
        }
    }
}

enum AppPaths {
    /// `MURMUR_DATA_DIR` points the app at another library — handy for demos, screenshots and tests.
    static let root: URL = make(ProcessInfo.processInfo.environment["MURMUR_DATA_DIR"].map { URL(fileURLWithPath: $0, isDirectory: true) }
        ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Murmur", isDirectory: true))
    static let transcripts = make(root.appendingPathComponent("Transcripts", isDirectory: true))
    static let models = make(root.appendingPathComponent("Models", isDirectory: true))
    static let recordings = make(root.appendingPathComponent("Recordings", isDirectory: true))
    static let clips = make(FileManager.default.urls(for: .moviesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Murmur Clips", isDirectory: true))
    static let tools = make(root.appendingPathComponent("Tools", isDirectory: true))
    static let diarizationModels = make(root.appendingPathComponent("Models/Speakers", isDirectory: true))
    /// Models the user already downloaded by hand are picked up from here too.
    static let legacyModels = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("whisper-models", isDirectory: true)

    private static func make(_ url: URL) -> URL {
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
}

enum Languages {
    static let all: [(code: String, name: String)] = [
        ("auto", "Определять автоматически"),
        ("ru", "Русский"), ("en", "English"), ("uk", "Українська"), ("be", "Беларуская"),
        ("kk", "Қазақша"), ("de", "Deutsch"), ("fr", "Français"), ("es", "Español"),
        ("it", "Italiano"), ("pt", "Português"), ("pl", "Polski"), ("tr", "Türkçe"),
        ("ar", "العربية"), ("he", "עברית"), ("zh", "中文"), ("ja", "日本語"), ("ko", "한국어"),
        ("hi", "हिन्दी"), ("nl", "Nederlands"), ("sv", "Svenska"), ("cs", "Čeština"),
        ("ka", "ქართული"), ("hy", "Հայերեն"), ("az", "Azərbaycan"), ("uz", "Oʻzbek"),
    ]

    static func name(_ code: String?) -> String {
        guard let code else { return "—" }
        return all.first { $0.code == code }?.name ?? code.uppercased()
    }
}

enum Format {
    static func time(_ seconds: Double, alwaysHours: Bool = false) -> String {
        let s = max(0, Int(seconds.rounded(.down)))
        let h = s / 3600, m = (s % 3600) / 60, sec = s % 60
        return h > 0 || alwaysHours
            ? String(format: "%d:%02d:%02d", h, m, sec)
            : String(format: "%d:%02d", m, sec)
    }

    static func duration(_ seconds: Double?) -> String {
        guard let seconds, seconds.isFinite else { return "—" }
        let s = Int(seconds.rounded())
        if s >= 3600 { return "\(s / 3600) ч \((s % 3600) / 60) мин" }
        if s >= 60 { return "\(s / 60) мин \(s % 60) с" }
        return "\(s) с"
    }
}
