import AVFoundation

/// Everything the player's timeline draws: loudness peaks plus who speaks, chapters and ad zones along the way.
struct WaveData: Equatable {
    var peaks: [Float]               // 0…1 per bin
    var speakers: [Int?]             // speaker per bin, when known
    var chapters: [(fraction: Double, title: String)]
    var ads: [ClosedRange<Double>]   // fractions of the duration
    var duration: Double

    static func == (a: WaveData, b: WaveData) -> Bool {
        a.peaks == b.peaks && a.speakers == b.speakers && a.ads == b.ads && a.duration == b.duration
            && a.chapters.map(\.title) == b.chapters.map(\.title)
    }

    init(peaks: [Float], transcript t: Transcript) {
        self.peaks = peaks
        duration = max(0.1, t.duration ?? 1)
        let n = peaks.count
        let segs = t.segments
        let duration = self.duration
        speakers = t.hasSpeakers ? (0..<n).map { i in
            let time = (Double(i) + 0.5) / Double(n) * duration
            var lo = 0, hi = segs.count - 1, found: Int?
            while lo <= hi {
                let mid = (lo + hi) / 2
                if segs[mid].start <= time { found = mid; lo = mid + 1 } else { hi = mid - 1 }
            }
            guard let f = found, segs[f].end + 1.5 >= time else { return nil }
            return segs[f].speaker
        } : Array(repeating: nil, count: n)
        chapters = (t.analysis?.chapters ?? []).map { ($0.start / duration, $0.title) }
        ads = (t.analysis?.ads ?? []).map { ($0.start / duration)...($0.end / duration) }
    }
}

enum Waveform {
    private static let dir: URL = {
        let d = AppPaths.root.appendingPathComponent("Waveforms", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }()

    /// Peaks for the timeline, decoded at a low sample rate in one streaming pass and cached on disk.
    static func peaks(for url: URL, id: UUID, bins: Int = 1200) async -> [Float]? {
        let cache = dir.appendingPathComponent("\(id.uuidString).bin")
        if let data = try? Data(contentsOf: cache), data.count == bins * 4 {
            return data.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
        }
        let asset = AVURLAsset(url: url)
        guard let track = try? await asset.loadTracks(withMediaType: .audio).first,
              let duration = try? await asset.load(.duration).seconds, duration > 0,
              let reader = try? AVAssetReader(asset: asset) else { return nil }
        let rate = 8000.0
        // Every LPCM key must be present: AVAssetReaderTrackOutput throws an ObjC exception on incomplete settings.
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate, AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsNonInterleaved: false,
            AVLinearPCMIsBigEndianKey: false,
        ])
        reader.add(output)
        guard reader.startReading() else { return nil }
        let perBin = max(1, Int(duration * rate) / bins)
        var peaks = [Float](repeating: 0, count: bins)
        var index = 0
        while let buffer = output.copyNextSampleBuffer(), let block = CMSampleBufferGetDataBuffer(buffer) {
            var length = 0
            var pointer: UnsafeMutablePointer<CChar>?
            guard CMBlockBufferGetDataPointer(block, atOffset: 0, lengthAtOffsetOut: nil, totalLengthOut: &length,
                                              dataPointerOut: &pointer) == noErr, let pointer else { continue }
            pointer.withMemoryRebound(to: Float.self, capacity: length / 4) { samples in
                for i in 0..<(length / 4) {
                    let bin = min(bins - 1, index / perBin)
                    let v = abs(samples[i])
                    if v > peaks[bin] { peaks[bin] = v }
                    index += 1
                }
            }
        }
        let top = max(0.001, peaks.max() ?? 1)
        peaks = peaks.map { sqrt($0 / top) }            // sqrt so quiet speech is still visible
        try? peaks.withUnsafeBytes { Data($0) }.write(to: cache)
        return peaks
    }
}
