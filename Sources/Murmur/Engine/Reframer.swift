import AVFoundation
import Vision

/// One point of the virtual camera path: where the 9:16 window sits at a moment of the clip.
struct CropKey: Codable, Hashable {
    var t: Double        // seconds from clip start
    var x: Double        // crop position, 0 = left edge, 1 = right edge
    var cut: Bool        // jump here instead of panning (switching to another person)
}

enum CropPath {
    /// Crop position at time `t`: pans between ordinary keys, holds until a cut.
    static func value(_ keys: [CropKey], at t: Double) -> Double {
        guard let first = keys.first else { return 0.5 }
        guard t > first.t else { return first.x }
        for i in 1..<keys.count where keys[i].t >= t {
            let a = keys[i - 1], b = keys[i]
            if b.cut { return a.x }
            let f = (t - a.t) / max(0.001, b.t - a.t)
            let eased = f * f * (3 - 2 * f)        // smoothstep: no robotic linear pans
            return a.x + (b.x - a.x) * eased
        }
        return keys.last!.x
    }
}

/// Auto-reframing for vertical clips: follows the person who is talking, cuts between people in interviews,
/// ignores jitter, and holds position when faces disappear (a hand in front of the lens, a cutaway).
enum Reframer {
    private struct Face { let cx: Double; let width: Double; let mouth: Double }
    private struct Sample {
        let t: Double
        let faces: [Face]
        let salientX: Double?
        var scene = 0
        var sceneStart: Double?     // exact time of the source's own camera cut, if this sample opens a new shot
    }

    static let sampleStep = 0.33

    static func plan(source: URL, start: Double, end: Double) async -> [CropKey]? {
        let asset = AVURLAsset(url: source)
        guard let track = try? await asset.loadTracks(withMediaType: .video).first,
              let natural = try? await track.load(.naturalSize),
              let transform = try? await track.load(.preferredTransform) else { return nil }
        let shown = CGRect(origin: .zero, size: natural).applying(transform)
        let window = (9.0 / 16.0) / abs(shown.width / shown.height)     // share of frame width that is visible
        guard window < 0.98 else { return [CropKey(t: 0, x: 0.5, cut: false)] }

        let samples = await analyze(asset: asset, start: start, end: end)
        guard !samples.isEmpty else { return nil }
        // Loudness around every sample: the speaker's mouth opens in time with it.
        let audio = (try? await AudioLoader.load(url: source, range: start...end))?.samples ?? []
        let loudness = samples.map { s -> Double in
            let i0 = max(0, Int((s.t - 0.15) * 16000)), i1 = min(audio.count, Int((s.t + 0.15) * 16000))
            guard i1 > i0 else { return 0 }
            var sum: Float = 0
            for i in stride(from: i0, to: i1, by: 2) { sum += audio[i] * audio[i] }
            return Double(sqrt(sum / Float((i1 - i0) / 2 + 1)))
        }
        return smooth(chooseTargets(samples, loudness: loudness), window: window)
    }

    // MARK: Detection

    private static func analyze(asset: AVURLAsset, start: Double, end: Double) async -> [Sample] {
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 640, height: 640)
        generator.requestedTimeToleranceBefore = CMTime(seconds: 0.1, preferredTimescale: 600)
        generator.requestedTimeToleranceAfter = CMTime(seconds: 0.1, preferredTimescale: 600)

        var samples: [Sample] = []
        var t = 0.0
        var lastSignature: [UInt8]?
        var scene = 0
        while start + t < end {
            if let image = try? await generator.image(at: CMTime(seconds: start + t, preferredTimescale: 600)).image {
                // Multi-camera interviews cut between angles: detect those cuts so framing jumps on the same frame.
                let signature = Self.signature(image)
                var sceneStart: Double?
                if let last = lastSignature, Self.difference(last, signature) > 38, let prevT = samples.last?.t {
                    scene += 1
                    sceneStart = await refineCut(generator, from: start + prevT, to: start + t, before: last) - start
                }
                lastSignature = signature
                let landmarks = VNDetectFaceLandmarksRequest()
                let handler = VNImageRequestHandler(cgImage: image)
                try? handler.perform([landmarks])
                let faces: [Face] = (landmarks.results ?? [])
                    .filter { $0.boundingBox.width > 0.04 }            // ignore tiny background faces
                    .map { f in
                        var mouth = 0.0
                        if let lips = f.landmarks?.innerLips?.normalizedPoints, !lips.isEmpty {
                            let ys = lips.map { Double($0.y) }
                            mouth = (ys.max()! - ys.min()!)            // already relative to the face box
                        }
                        return Face(cx: Double(f.boundingBox.midX), width: Double(f.boundingBox.width), mouth: mouth)
                    }
                var salient: Double?
                if faces.isEmpty {
                    let attention = VNGenerateAttentionBasedSaliencyImageRequest()
                    try? handler.perform([attention])
                    if let obj = (attention.results?.first as? VNSaliencyImageObservation)?.salientObjects?
                        .max(by: { $0.boundingBox.width * $0.boundingBox.height < $1.boundingBox.width * $1.boundingBox.height }) {
                        salient = Double(obj.boundingBox.midX)
                    }
                }
                samples.append(Sample(t: t, faces: faces, salientX: salient, scene: scene, sceneStart: sceneStart))
            }
            t += sampleStep
        }
        return samples
    }

    /// 16×9 grayscale thumbnail used to spot hard cuts between camera angles.
    private static func signature(_ image: CGImage) -> [UInt8] {
        var pixels = [UInt8](repeating: 0, count: 16 * 9)
        pixels.withUnsafeMutableBytes { buf in
            guard let ctx = CGContext(data: buf.baseAddress, width: 16, height: 9, bitsPerComponent: 8, bytesPerRow: 16,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return }
            ctx.interpolationQuality = .low
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: 16, height: 9))
        }
        return pixels
    }

    private static func difference(_ a: [UInt8], _ b: [UInt8]) -> Double {
        Double(zip(a, b).reduce(0) { $0 + abs(Int($1.0) - Int($1.1)) }) / Double(a.count)
    }

    /// Narrows a detected cut down to ~40 ms by bisection, so the reframe lands on the same frame as the source cut.
    private static func refineCut(_ generator: AVAssetImageGenerator, from a: Double, to b: Double, before: [UInt8]) async -> Double {
        var lo = a, hi = b
        for _ in 0..<3 {
            let mid = (lo + hi) / 2
            guard let img = try? await generator.image(at: CMTime(seconds: mid, preferredTimescale: 600)).image else { break }
            if difference(before, signature(img)) > 38 { hi = mid } else { lo = mid }
        }
        return hi
    }

    // MARK: Who to frame

    /// Links faces across samples into tracks (people), then picks the speaker: the track whose lips move most,
    /// with hysteresis so the camera doesn't flip-flop between people.
    private static func chooseTargets(_ samples: [Sample], loudness: [Double]) -> [(t: Double, x: Double?, track: Int?, sceneStart: Double?)] {
        var trackX: [Double] = []
        var tracked: [[(track: Int, face: Face)]] = []
        var base = 0                                          // track ids restart (higher) at every new shot
        for s in samples {
            if s.sceneStart != nil {
                base += max(trackX.count, 1)
                trackX.removeAll()                            // new shot: nobody carries over
            }
            var used = Set<Int>()
            var row: [(Int, Face)] = []
            for f in s.faces.sorted(by: { $0.width > $1.width }) {
                let match = trackX.indices.filter { !used.contains($0) }.min { abs(trackX[$0] - f.cx) < abs(trackX[$1] - f.cx) }
                let local: Int
                if let m = match, abs(trackX[m] - f.cx) < 0.15 { local = m } else { trackX.append(f.cx); local = trackX.count - 1 }
                trackX[local] = f.cx
                used.insert(local)
                row.append((base + local, f))
            }
            tracked.append(row)
        }

        // Is this person talking around sample i? Lips moving in sync with the loudness of the audio (audio-visual
        // correlation) is the strongest cue; plain lip movement is a weaker one. Only samples of the same shot count.
        func activity(_ track: Int, around i: Int) -> Double {
            let r = (max(0, i - 4)...min(tracked.count - 1, i + 4)).filter { samples[$0].scene == samples[i].scene }
            let pairs = r.compactMap { j in tracked[j].first { $0.track == track }.map { ($0.face.mouth, loudness[safe: j] ?? 0) } }
            guard pairs.count >= 3 else { return 0 }
            let n = Double(pairs.count)
            let mx = pairs.reduce(0) { $0 + $1.0 } / n, my = pairs.reduce(0) { $0 + $1.1 } / n
            var sxy = 0.0, sxx = 0.0, syy = 0.0
            for (x, y) in pairs { sxy += (x - mx) * (y - my); sxx += (x - mx) * (x - mx); syy += (y - my) * (y - my) }
            let corr = sxx > 1e-9 && syy > 1e-12 ? sxy / sqrt(sxx * syy) : 0
            let movement = sxx / n
            return max(0, corr) * 0.006 + movement
        }

        var out: [(t: Double, x: Double?, track: Int?, sceneStart: Double?)] = []
        var current: Int?
        var challenger: (track: Int, since: Double)?
        var lastSeen: (x: Double, t: Double)?
        for (i, s) in samples.enumerated() {
            let row = tracked[i]
            if s.sceneStart != nil { current = nil; challenger = nil; lastSeen = nil }
            if row.isEmpty {
                // Nobody visible: hold the last framing for a while (hand in front, turned away), then fall back to what stands out.
                if let last = lastSeen, s.t - last.t < 4 { out.append((s.t, last.x, current, s.sceneStart)) }
                else { out.append((s.t, s.salientX, nil, s.sceneStart)) }
                continue
            }
            // Lips moving wins; a bigger (closer) face breaks ties and wins the first look at a new shot.
            let scored = row.map { (track: $0.track, face: $0.face, score: activity($0.track, around: i) * 100 + $0.face.width * 0.6) }
            let best = scored.max { $0.score < $1.score }!
            if current == nil || !row.contains(where: { $0.track == current }) {
                current = best.track
                challenger = nil
            } else if best.track != current {
                let cur = scored.first { $0.track == current }!
                if best.score > cur.score * 1.5 + 0.0005 {
                    if let c = challenger, c.track == best.track {
                        if s.t - c.since >= 1.0 { current = best.track; challenger = nil }
                    } else {
                        challenger = (best.track, s.t)
                    }
                } else {
                    challenger = nil
                }
            }
            let face = row.first { $0.track == current }!.face
            lastSeen = (face.cx, s.t)
            out.append((s.t, face.cx, current, s.sceneStart))
        }
        return out
    }

    // MARK: Camera path

    /// Turns per-sample targets into a calm camera: a dead zone against jitter, eased pans, and hard cuts on person changes.
    private static func smooth(_ targets: [(t: Double, x: Double?, track: Int?, sceneStart: Double?)], window: Double) -> [CropKey] {
        func crop(_ cx: Double) -> Double { min(1, max(0, (cx - window / 2) / (1 - window))) }
        let deadZone = 0.12 * window / max(0.01, 1 - window) + 0.04

        var keys: [CropKey] = []
        var position: Double?
        var track: Int?
        var pending: [Double] = []
        for target in targets {
            guard let cx = target.x else { continue }
            let want = crop(cx)
            guard let pos = position else {
                position = want
                track = target.track
                keys.append(CropKey(t: 0, x: want, cut: false))
                continue
            }
            if let cutAt = target.sceneStart {
                // The source itself cut to another camera: reframe on that exact frame — unless the framing barely changes
                // (shaky handheld footage can look like a cut), in which case the camera just carries on.
                track = target.track
                if abs(want - pos) > deadZone {
                    keys.append(CropKey(t: cutAt, x: want, cut: true))
                    position = want
                    pending = []
                }
                continue
            }
            if let tr = target.track, let cur = track, tr != cur, abs(want - pos) > deadZone {
                // Different person: cut, like an editor would.
                keys.append(CropKey(t: target.t, x: want, cut: true))
                position = want
                track = tr
                pending = []
                continue
            }
            track = target.track ?? track
            pending.append(want)
            if pending.count > 6 { pending.removeFirst() }
            let avg = pending.reduce(0, +) / Double(pending.count)
            if abs(avg - pos) > deadZone {
                keys.append(CropKey(t: target.t, x: avg, cut: false))
                position = avg
            }
        }
        if keys.isEmpty { keys = [CropKey(t: 0, x: 0.5, cut: false)] }
        // Pans take at least 1.2 s, so the camera glides rather than jumps.
        var eased: [CropKey] = [keys[0]]
        for k in keys.dropFirst() {
            if !k.cut, let prev = eased.last, k.t - prev.t < 1.2 {
                eased.append(CropKey(t: prev.t + 1.2, x: k.x, cut: false))
            } else {
                eased.append(k)
            }
        }
        // A stretched pan must still end before the next cut, or the path would run backwards in time.
        for i in eased.indices.dropLast().reversed() where !eased[i].cut {
            let next = eased[i + 1]
            if eased[i].t >= next.t { eased[i].t = max(i > 0 ? eased[i - 1].t + 0.05 : 0, next.t - 0.05) }
        }
        return eased.enumerated().filter { $0.offset == 0 || $0.element.t > eased[$0.offset - 1].t }.map(\.element)
    }
}
