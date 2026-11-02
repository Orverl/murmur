import AVFoundation

struct LoadedAudio {
    var samples: [Float]
    var duration: Double
    var hasVideo: Bool
}

/// Decodes any audio or video file AVFoundation understands into 16 kHz mono Float32 PCM — the format Whisper expects.
enum AudioLoader {
    static let sampleRate = 16_000

    static func load(url: URL) async throws -> LoadedAudio {
        try await load(url: url, range: nil)
    }

    /// Only part of the file — e.g. a clip's range, without decoding an hour of audio.
    static func load(url: URL, range: ClosedRange<Double>?) async throws -> LoadedAudio {
        let asset = AVURLAsset(url: url)
        guard let track = try await asset.loadTracks(withMediaType: .audio).first else {
            throw MurmurError.noAudioTrack
        }
        let hasVideo = !(try await asset.loadTracks(withMediaType: .video)).isEmpty
        let duration = try await asset.load(.duration).seconds

        let reader = try AVAssetReader(asset: asset)
        if let range {
            reader.timeRange = CMTimeRange(start: CMTime(seconds: range.lowerBound, preferredTimescale: 600),
                                           end: CMTime(seconds: range.upperBound, preferredTimescale: 600))
        }
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsNonInterleaved: false,
            AVLinearPCMIsBigEndianKey: false,
        ])
        output.alwaysCopiesSampleData = false
        reader.add(output)
        guard reader.startReading() else {
            throw MurmurError.audioReadFailed(reader.error?.localizedDescription ?? "неизвестная ошибка")
        }

        var samples: [Float] = []
        if duration.isFinite { samples.reserveCapacity(Int(duration) * sampleRate + sampleRate) }
        while let buffer = output.copyNextSampleBuffer() {
            guard let block = CMSampleBufferGetDataBuffer(buffer) else { continue }
            let length = CMBlockBufferGetDataLength(block)
            let count = length / MemoryLayout<Float>.size
            let start = samples.count
            samples.append(contentsOf: repeatElement(0, count: count))
            samples.withUnsafeMutableBytes { raw in
                _ = CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: length,
                                               destination: raw.baseAddress! + start * MemoryLayout<Float>.size)
            }
        }
        if reader.status == .failed {
            throw MurmurError.audioReadFailed(reader.error?.localizedDescription ?? "неизвестная ошибка")
        }
        let realDuration = duration.isFinite ? duration : Double(samples.count) / Double(sampleRate)
        return LoadedAudio(samples: samples, duration: realDuration, hasVideo: hasVideo)
    }
}
