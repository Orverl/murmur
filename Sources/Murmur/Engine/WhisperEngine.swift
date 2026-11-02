import Foundation
import whisper

struct TranscriptionResult {
    var segments: [Segment]
    var language: String?
}

/// Thin wrapper over whisper.cpp. Keeps the last loaded model in memory so back-to-back files start instantly.
final class WhisperEngine: @unchecked Sendable {
    static let shared = WhisperEngine()

    private let lock = NSLock()
    private var context: OpaquePointer?
    private var loadedPath: String?

    deinit { shutdown() }

    /// Releases the model and its Metal buffers. Must run before the process exits,
    /// otherwise ggml's Metal backend asserts during static teardown.
    func shutdown() {
        lock.lock()
        defer { lock.unlock() }
        if let context { whisper_free(context) }
        context = nil
        loadedPath = nil
    }

    func transcribe(
        modelPath: String,
        samples: [Float],
        options: TranscriptOptions,
        onProgress: @escaping (Double) -> Void,
        onSegment: @escaping (Segment) -> Void,
        shouldCancel: @escaping () -> Bool
    ) throws -> TranscriptionResult {
        lock.lock()
        defer { lock.unlock() }

        let ctx = try loadModel(at: modelPath)
        let box = CallbackBox(onProgress: onProgress, onSegment: onSegment, shouldCancel: shouldCancel)
        let boxPtr = Unmanaged.passRetained(box).toOpaque()
        defer { Unmanaged<CallbackBox>.fromOpaque(boxPtr).release() }

        var params = whisper_full_default_params(options.highAccuracy ? WHISPER_SAMPLING_BEAM_SEARCH : WHISPER_SAMPLING_GREEDY)
        params.n_threads = Int32(max(2, min(8, ProcessInfo.processInfo.activeProcessorCount - 2)))
        params.translate = options.translate
        params.print_progress = false
        params.print_realtime = false
        params.print_timestamps = false
        params.print_special = false
        params.suppress_nst = true
        params.token_timestamps = true
        if options.highAccuracy { params.beam_search.beam_size = 5 }

        let language = strdup(options.language.isEmpty ? "auto" : options.language)
        let prompt = options.prompt.isEmpty ? nil : strdup(options.prompt)
        defer { free(language); free(prompt) }
        params.language = UnsafePointer(language)
        params.initial_prompt = prompt.map { UnsafePointer($0) }

        params.new_segment_callback = { ctx, _, nNew, user in
            guard let ctx, let user else { return }
            let box = Unmanaged<CallbackBox>.fromOpaque(user).takeUnretainedValue()
            let total = whisper_full_n_segments(ctx)
            for i in max(0, total - nNew)..<total {
                box.onSegment(WhisperEngine.segment(ctx, i))
            }
        }
        params.new_segment_callback_user_data = boxPtr
        params.progress_callback = { _, _, progress, user in
            guard let user else { return }
            Unmanaged<CallbackBox>.fromOpaque(user).takeUnretainedValue().onProgress(Double(progress) / 100)
        }
        params.progress_callback_user_data = boxPtr
        params.abort_callback = { user in
            guard let user else { return false }
            return Unmanaged<CallbackBox>.fromOpaque(user).takeUnretainedValue().shouldCancel()
        }
        params.abort_callback_user_data = boxPtr

        let code = samples.withUnsafeBufferPointer { buf in
            whisper_full(ctx, params, buf.baseAddress, Int32(buf.count))
        }
        if shouldCancel() { throw CancellationError() }
        guard code == 0 else { throw MurmurError.transcriptionFailed(Int(code)) }

        let segments = (0..<whisper_full_n_segments(ctx)).map { WhisperEngine.segment(ctx, $0) }
        let langID = whisper_full_lang_id(ctx)
        return TranscriptionResult(
            segments: segments.filter { !$0.text.isEmpty },
            language: langID >= 0 ? String(cString: whisper_lang_str(langID)) : nil
        )
    }

    private func loadModel(at path: String) throws -> OpaquePointer {
        if let context, loadedPath == path { return context }
        if let context { whisper_free(context); self.context = nil }
        var cparams = whisper_context_default_params()
        cparams.use_gpu = true
        cparams.flash_attn = true
        guard let ctx = whisper_init_from_file_with_params(path, cparams) else {
            throw MurmurError.modelLoadFailed
        }
        context = ctx
        loadedPath = path
        return ctx
    }

    private static func segment(_ ctx: OpaquePointer, _ i: Int32) -> Segment {
        Segment(
            start: Double(whisper_full_get_segment_t0(ctx, i)) / 100,
            end: Double(whisper_full_get_segment_t1(ctx, i)) / 100,
            text: String(cString: whisper_full_get_segment_text(ctx, i)).trimmingCharacters(in: .whitespacesAndNewlines),
            words: words(ctx, i)
        )
    }

    /// Glues sub-word tokens into words. A token that starts with a space opens a new word.
    /// Bytes are collected first because one Cyrillic letter can be split across two tokens.
    private static func words(_ ctx: OpaquePointer, _ i: Int32) -> [Word]? {
        let eot = whisper_token_eot(ctx)
        var words: [Word] = []
        var bytes: [UInt8] = []
        var start: Int64 = 0, end: Int64 = 0

        func flush() {
            let text = String(decoding: bytes, as: UTF8.self)
            if !text.trimmingCharacters(in: .whitespaces).isEmpty {
                words.append(Word(text: text, start: Double(start) / 100, end: Double(end) / 100))
            }
            bytes = []
        }

        for j in 0..<whisper_full_n_tokens(ctx, i) {
            let data = whisper_full_get_token_data(ctx, i, j)
            guard data.id < eot, let cText = whisper_full_get_token_text(ctx, i, j) else { continue }
            let tokenBytes = Array(UnsafeBufferPointer(start: UnsafeRawPointer(cText).assumingMemoryBound(to: UInt8.self),
                                                       count: strlen(cText)))
            guard !tokenBytes.isEmpty else { continue }
            if tokenBytes.first == 0x20, !bytes.isEmpty { flush() }
            if bytes.isEmpty { start = data.t0 }
            bytes += tokenBytes
            end = data.t1
        }
        if !bytes.isEmpty { flush() }
        return words.isEmpty ? nil : words
    }
}

private final class CallbackBox {
    let onProgress: (Double) -> Void
    let onSegment: (Segment) -> Void
    let shouldCancel: () -> Bool

    init(onProgress: @escaping (Double) -> Void, onSegment: @escaping (Segment) -> Void, shouldCancel: @escaping () -> Bool) {
        self.onProgress = onProgress
        self.onSegment = onSegment
        self.shouldCancel = shouldCancel
    }
}
