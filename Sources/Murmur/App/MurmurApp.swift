import SwiftUI
import UniformTypeIdentifiers

@main
enum Entry {
    static func main() {
        if CommandLine.arguments.contains("--reframe-test") {
            CLI.reframeTest()
        } else if CommandLine.arguments.contains("--translate") {
            CLI.translate()
        } else if CommandLine.arguments.contains("--render-clip") {
            CLI.renderClip()
        } else if CommandLine.arguments.contains("--analyze") {
            CLI.analyze()
        } else if CommandLine.arguments.contains("--transcribe") {
            CLI.run()
        } else {
            MurmurApp.main()
        }
    }
}

/// Handles files dropped on the Dock icon or opened with "Open With → Murmur".
final class AppDelegate: NSObject, NSApplicationDelegate {
    func application(_ application: NSApplication, open urls: [URL]) {
        MainActor.assumeIsolated {
            // macOS may re-deliver the last opened file on relaunch; show the existing transcript instead of duplicating it.
            let library = Library.shared
            let fresh = urls.filter { url in !library.transcripts.contains { $0.sourcePath == url.path } }
            if fresh.isEmpty, let existing = library.transcripts.first(where: { $0.sourcePath == urls.first?.path }) {
                library.selectedID = existing.id
            } else {
                library.add(fresh)
            }
        }
    }

    func applicationWillFinishLaunching(_ notification: Notification) {
        UserDefaults.standard.register(defaults: ["NSQuitAlwaysKeepsWindows": false])
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        MainActor.assumeIsolated {
            PlainPasteboard.shared.start()
            AppearanceChoice.apply()
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        WhisperEngine.shared.shutdown()
        MainActor.assumeIsolated { AIEngine.shared.shutdown() }
    }
}

struct MurmurApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var library = Library.shared
    @State private var models = ModelManager.shared
    @AppStorage(Keys.menuBar) private var showMenuBar = true

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environment(library)
                .environment(models)
                .frame(minWidth: 1100, minHeight: 680)
        }
        .windowToolbarStyle(.unified)
        // Every launch starts clean: no restored toolbar state, no re-opened files.
        .restorationBehavior(.disabled)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Новая расшифровка") { library.selectedID = nil }
                    .keyboardShortcut("n")
                Button("Открыть файлы…") { FilePicker.pick { library.add($0) } }
                    .keyboardShortcut("o")
                Button("Скачать по ссылке…") { library.selectedID = nil; library.showDownloader = true }
                    .keyboardShortcut("l")
                Button("Записать созвон") { library.selectedID = nil; library.showRecorder = true }
                    .keyboardShortcut("r", modifiers: [.command, .shift])
            }
        }

        Settings {
            SettingsView()
                .environment(models)
        }

        MenuBarExtra("Murmur", systemImage: CallRecorder.shared.state == .recording ? "record.circle.fill" : "waveform",
                     isInserted: $showMenuBar) {
            MenuBarContent()
                .environment(library)
        }
    }
}

enum FilePicker {
    static let types: [UTType] = [.audio, .movie, .audiovisualContent]

    @MainActor
    static func pick(_ completion: ([URL]) -> Void) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = types
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.message = "Выберите аудио или видео для расшифровки"
        if panel.runModal() == .OK { completion(panel.urls) }
    }
}

/// Headless mode for scripting and testing: `Murmur --transcribe file.m4a [--model path] [--lang ru]`
enum CLI {
    /// `Murmur --analyze "<title prefix>"`: runs the AI analysis on a saved transcript and prints it as JSON.
    static func analyze() {
        let args = CommandLine.arguments
        guard let i = args.firstIndex(of: "--analyze"), args.indices.contains(i + 1) else { exit(2) }
        let prefix = args[i + 1]
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let files = (try? FileManager.default.contentsOfDirectory(at: AppPaths.transcripts, includingPropertiesForKeys: nil)) ?? []
        guard var t = files.compactMap({ try? decoder.decode(Transcript.self, from: Data(contentsOf: $0)) })
            .first(where: { $0.title.hasPrefix(prefix) }) else { print("not found"); exit(1) }
        let model = UserDefaults.standard.string(forKey: Keys.ollamaModel) ?? "qwen3:8b"
        let done = DispatchSemaphore(value: 0)
        Task.detached {
            let started = Date()
            do {
                let a = try await Analyzer.analyze(t, model: model.isEmpty ? "qwen3:8b" : model) { p in
                    FileHandle.standardError.write("progress \(Int(p * 100))%\n".data(using: .utf8)!)
                }
                let enc = JSONEncoder()
                enc.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes]
                print(String(decoding: try enc.encode(a), as: UTF8.self))
                print(String(format: "time=%.1fs lines=%d", Date().timeIntervalSince(started), TranscriptLines(t).lines.count))
                if args.contains("--save") {
                    t.analysis = a
                    let e = JSONEncoder()
                    e.dateEncodingStrategy = .iso8601
                    try e.encode(t).write(to: AppPaths.transcripts.appendingPathComponent("\(t.id.uuidString).json"), options: .atomic)
                    print("saved")
                }
            } catch {
                print("error: \(error)")
            }
            done.signal()
        }
        done.wait()
        exit(0)
    }

    /// `Murmur --render-clip "<title prefix>" out.mp4 [karaoke|bold|neon|minimal]`: renders the top AI highlight.
    static func renderClip() {
        let args = CommandLine.arguments
        guard let i = args.firstIndex(of: "--render-clip"), args.indices.contains(i + 2) else { exit(2) }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let files = (try? FileManager.default.contentsOfDirectory(at: AppPaths.transcripts, includingPropertiesForKeys: nil)) ?? []
        guard let t = files.compactMap({ try? decoder.decode(Transcript.self, from: Data(contentsOf: $0)) })
            .first(where: { $0.title.hasPrefix(args[i + 1]) }) else { print("not found"); exit(1) }
        let h = t.analysis?.highlights.first ?? Highlight(start: 0, end: min(20, t.duration ?? 20), title: "", hook: "Тестовый клип", score: 5)
        let words = t.segments.filter { $0.end > h.start && $0.start < h.end }.flatMap { $0.words ?? [] }
        let style = args.indices.contains(i + 3) ? SubtitleStyle(rawValue: args[i + 3]) ?? .karaoke : .karaoke
        let spec = ClipSpec(source: t.sourceURL, hasVideo: t.hasVideo, start: h.start, end: h.end, words: words,
                            style: style, title: h.hook)
        let done = DispatchSemaphore(value: 0)
        Task.detached {
            let started = Date()
            do {
                try await ClipRenderer.render(spec, to: URL(fileURLWithPath: args[i + 2])) { _ in }
                print(String(format: "rendered %.1fs clip in %.1fs (video=%@, words=%d, groups=%d)", spec.duration,
                             Date().timeIntervalSince(started), t.hasVideo ? "yes" : "no", words.count, ClipRenderer.captionGroups(spec).count))
            } catch {
                print("error: \(error)")
            }
            done.signal()
        }
        done.wait()
        exit(0)
    }

    /// `Murmur --translate "<title prefix>" English`: prints the first translated lines.
    static func translate() {
        let args = CommandLine.arguments
        guard let i = args.firstIndex(of: "--translate"), args.indices.contains(i + 2) else { exit(2) }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let files = (try? FileManager.default.contentsOfDirectory(at: AppPaths.transcripts, includingPropertiesForKeys: nil)) ?? []
        guard let t = files.compactMap({ try? decoder.decode(Transcript.self, from: Data(contentsOf: $0)) })
            .first(where: { $0.title.hasPrefix(args[i + 1]) }) else { print("not found"); exit(1) }
        let segs = Array(t.segments.prefix(8))
        let done = DispatchSemaphore(value: 0)
        Task.detached {
            let started = Date()
            do {
                try await Translator.translate(segs, to: args[i + 2], model: "qwen3:8b") { batch, _ in
                    for s in segs { print("\(s.text)\n  → \(batch[s.id] ?? "—")") }
                }
                print(String(format: "time=%.1fs", Date().timeIntervalSince(started)))
            } catch { print("error: \(error)") }
            done.signal()
        }
        done.wait()
        exit(0)
    }

    /// `Murmur --reframe-test video.mp4 start end out.mp4`: auto-reframes a range and renders it (no captions).
    static func reframeTest() {
        let a = CommandLine.arguments
        guard let i = a.firstIndex(of: "--reframe-test"), a.indices.contains(i + 4),
              let start = Double(a[i + 2]), let end = Double(a[i + 3]) else { exit(2) }
        let src = URL(fileURLWithPath: a[i + 1])
        let done = DispatchSemaphore(value: 0)
        Task.detached {
            let t0 = Date()
            let path = await Reframer.plan(source: src, start: start, end: end)
            let analysis = Date().timeIntervalSince(t0)
            print("keys:", (path ?? []).map { String(format: "%@%.1fs→%.2f", $0.cut ? "✂︎" : "", $0.t, $0.x) }.joined(separator: " "))
            let spec = ClipSpec(source: src, hasVideo: true, start: start, end: end, words: [], cropPath: path, zoomStyle: .smooth)
            do {
                try await ClipRenderer.render(spec, to: URL(fileURLWithPath: a[i + 4])) { _ in }
                print(String(format: "analysis=%.1fs total=%.1fs cuts=%d", analysis, Date().timeIntervalSince(t0), path?.filter(\.cut).count ?? 0))
            } catch { print("error: \(error)") }
            done.signal()
        }
        done.wait()
        exit(0)
    }

    static func run() {
        let args = CommandLine.arguments
        func value(_ flag: String) -> String? {
            args.firstIndex(of: flag).flatMap { args.indices.contains($0 + 1) ? args[$0 + 1] : nil }
        }
        guard let file = value("--transcribe") else { print("usage: Murmur --transcribe <file> [--model <path>] [--lang ru] [--speakers] [--num-speakers N] [--words]"); exit(2) }
        var options = TranscriptOptions.current()
        options.language = value("--lang") ?? "auto"
        options.diarize = args.contains("--speakers")
        options.speakerCount = value("--num-speakers").flatMap(Int.init) ?? 0
        let modelPath = value("--model")
            ?? MainActor.assumeIsolated { ModelManager.shared.path(for: options.modelID) }
        guard let modelPath else { print("model not found"); exit(1) }

        let done = DispatchSemaphore(value: 0)
        Task.detached {
            do {
                let started = Date()
                let audio = try await AudioLoader.load(url: URL(fileURLWithPath: file))
                let loaded = Date()
                let result = try WhisperEngine.shared.transcribe(
                    modelPath: modelPath, samples: audio.samples, options: options,
                    onProgress: { _ in },
                    onSegment: { s in print("[\(Format.time(s.start)) → \(Format.time(s.end))] \(s.text)") },
                    shouldCancel: { false })
                var segments = result.segments
                if options.diarize {
                    let d0 = Date()
                    let turns = try await SpeakerDiarizer.shared.diarize(samples: audio.samples, speakerCount: options.speakerCount) { _ in }
                    segments = SpeakerAssigner.assign(segments, turns: turns)
                    print(String(format: "\n--- speakers (%.2fs, %d turns) ---", Date().timeIntervalSince(d0), turns.count))
                    for s in segments {
                        print("[\(Format.time(s.start))] Спикер \((s.speaker ?? -1) + 1): \(s.text)")
                    }
                }
                if args.contains("--words"), let w = segments.first?.words {
                    print("words[0]: " + w.map { "\($0.text.trimmingCharacters(in: .whitespaces))@\(String(format: "%.2f", $0.start))" }.joined(separator: " "))
                }
                let total = Date().timeIntervalSince(started)
                print(String(format: "\nlanguage=%@ segments=%d audio=%.1fs decode=%.2fs total=%.2fs (%.1fx realtime)",
                             result.language ?? "?", result.segments.count, audio.duration,
                             loaded.timeIntervalSince(started), total, audio.duration / total))
            } catch {
                print("error: \(error.localizedDescription)")
            }
            done.signal()
        }
        done.wait()
        WhisperEngine.shared.shutdown()
        exit(0)
    }
}
