import FluidAudio
import Foundation

struct SpeakerTurn {
    var start: Double
    var end: Double
    var speaker: Int
}

/// Finds who spoke when (pyannote segmentation + WeSpeaker embeddings via FluidAudio, on the Neural Engine).
final class SpeakerDiarizer: @unchecked Sendable {
    static let shared = SpeakerDiarizer()

    private var managers: [Int: OfflineDiarizerManager] = [:]

    func diarize(samples: [Float], speakerCount: Int, onProgress: @escaping @Sendable (Double) -> Void) async throws -> [SpeakerTurn] {
        let manager = try await manager(for: speakerCount)
        let result = try await manager.process(audio: samples) { done, total in
            if total > 0 { onProgress(Double(done) / Double(total)) }
        }
        // Speaker ids come back as arbitrary strings; number them in order of first appearance.
        var ids: [String: Int] = [:]
        return result.segments
            .sorted { $0.startTimeSeconds < $1.startTimeSeconds }
            .map { s in
                let index = ids[s.speakerId] ?? {
                    let next = ids.count
                    ids[s.speakerId] = next
                    return next
                }()
                return SpeakerTurn(start: Double(s.startTimeSeconds), end: Double(s.endTimeSeconds), speaker: index)
            }
    }

    private func manager(for speakerCount: Int) async throws -> OfflineDiarizerManager {
        if let m = managers[speakerCount] { return m }
        var config = OfflineDiarizerConfig.default
        if speakerCount > 0 { config.clustering.numSpeakers = speakerCount }
        let m = OfflineDiarizerManager(config: config)
        try await m.prepareModels(directory: AppPaths.diarizationModels)
        managers[speakerCount] = m
        return m
    }
}

enum SpeakerAssigner {
    /// Labels every word with the speaker talking at that moment, smooths out one-word flickers,
    /// and splits Whisper segments wherever the speaker changes.
    static func assign(_ segments: [Segment], turns: [SpeakerTurn]) -> [Segment] {
        guard !turns.isEmpty else { return segments }

        func speaker(_ start: Double, _ end: Double) -> Int? {
            let end = max(end, start + 0.01)
            var best: (overlap: Double, speaker: Int)?
            for t in turns where t.end > start && t.start < end {
                let overlap = min(t.end, end) - max(t.start, start)
                if overlap > (best?.overlap ?? 0) { best = (overlap, t.speaker) }
            }
            if let best { return best.speaker }
            // Silence between turns: take the nearest one within a second.
            let mid = (start + end) / 2
            let nearest = turns.min { distance($0, mid) < distance($1, mid) }
            return nearest.flatMap { distance($0, mid) < 1 ? $0.speaker : nil }
        }

        var out: [Segment] = []
        var lastSpeaker: Int?
        for seg in segments {
            guard let words = seg.words, !words.isEmpty else {
                var s = seg
                s.speaker = speaker(seg.start, seg.end) ?? lastSpeaker
                lastSpeaker = s.speaker
                out.append(s)
                continue
            }
            var labels = words.map { speaker($0.start, $0.end) }
            for i in labels.indices where labels[i] == nil { labels[i] = i > 0 ? labels[i - 1] : lastSpeaker }
            smooth(&labels)

            var start = 0
            for i in 1...words.count where i == words.count || labels[i] != labels[start] {
                let chunk = Array(words[start..<i])
                out.append(Segment(
                    start: chunk.first!.start,
                    end: chunk.last!.end,
                    text: chunk.map(\.text).joined().trimmingCharacters(in: .whitespaces),
                    words: chunk,
                    speaker: labels[start]
                ))
                start = i
            }
            lastSpeaker = labels.last ?? lastSpeaker
        }
        return renumber(out)
    }

    private static func distance(_ t: SpeakerTurn, _ time: Double) -> Double {
        time < t.start ? t.start - time : (time > t.end ? time - t.end : 0)
    }

    /// Runs of fewer than 3 words get the label of their neighbours — diarization boundaries are fuzzy.
    private static func smooth(_ labels: inout [Int?]) {
        var i = 0
        while i < labels.count {
            var j = i
            while j < labels.count, labels[j] == labels[i] { j += 1 }
            if j - i < 3, labels.count > 3 {
                let replacement = i > 0 ? labels[i - 1] : (j < labels.count ? labels[j] : labels[i])
                for k in i..<j { labels[k] = replacement }
            }
            i = j
        }
    }

    private static func renumber(_ segments: [Segment]) -> [Segment] {
        var map: [Int: Int] = [:]
        return segments.map { s in
            var s = s
            if let sp = s.speaker {
                s.speaker = map[sp] ?? { map[sp] = map.count; return map[sp]! }()
            }
            return s
        }
    }
}
