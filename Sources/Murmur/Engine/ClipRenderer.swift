import AppKit
import AVFoundation
import QuartzCore
import Vision

enum SubtitleStyle: String, CaseIterable, Codable, Identifiable {
    case karaoke, bold, neon, minimal
    var id: String { rawValue }

    var title: String {
        switch self {
        case .karaoke: "Караоке"
        case .bold: "Жирный"
        case .neon: "Неон"
        case .minimal: "Минимал"
        }
    }

    var uppercase: Bool { self == .karaoke || self == .bold }
}

enum SubtitlePosition: String, CaseIterable, Codable { case lower, middle }

/// Virtual camera zoom. No jump zooms: every change is eased, and the camera only "resets" on a cut.
enum ZoomStyle: String, CaseIterable, Codable, Identifiable {
    case none, smooth, accents
    var id: String { rawValue }
    var title: String {
        switch self {
        case .none: "Выкл"
        case .smooth: "Плавный наезд"
        case .accents: "Акценты"
        }
    }
}

struct ClipSpec {
    var source: URL
    var hasVideo: Bool
    var start: Double
    var end: Double
    var words: [Word]            // absolute times in the source
    var cropX = 0.5              // 0 = left edge of the frame, 1 = right edge
    var cropPath: [CropKey]?     // auto-reframing; overrides cropX when set
    var style: SubtitleStyle = .karaoke
    var position: SubtitlePosition = .lower
    var textScale = 1.0
    var title = ""
    var showTitle = true
    var fade = true
    var zoomStyle: ZoomStyle = .smooth

    var duration: Double { max(0.5, end - start) }
}

struct CaptionGroup: Identifiable {
    struct W { let text: String; let start: Double; let end: Double }
    let id: Int
    let start: Double            // relative to clip start
    let end: Double
    let words: [W]
}

enum ClipRenderer {
    static let size = CGSize(width: 1080, height: 1920)

    /// Short-form captions: 1–3 words per screen, breaking on punctuation and pauses.
    static func captionGroups(_ spec: ClipSpec) -> [CaptionGroup] {
        let words = spec.words.filter { $0.end > spec.start && $0.start < spec.end }
        var groups: [CaptionGroup] = []
        var current: [CaptionGroup.W] = []
        func flush(until next: Double?) {
            guard let first = current.first, let last = current.last else { return }
            let end = min(next ?? last.end, last.end + 0.6)
            groups.append(CaptionGroup(id: groups.count, start: first.start, end: max(end, first.start + 0.25), words: current))
            current = []
        }
        for w in words {
            var text = w.text.trimmingCharacters(in: .whitespaces)
            if spec.style.uppercase { text = text.uppercased() }
            guard !text.isEmpty else { continue }
            let rel = CaptionGroup.W(text: text, start: max(0, w.start - spec.start), end: min(spec.duration, w.end - spec.start))
            if let last = current.last {
                let chars = current.reduce(0) { $0 + $1.text.count } + text.count
                let pause = rel.start - last.end > 0.6
                let punct = last.text.last.map { ".!?,:;…".contains($0) } ?? false
                if current.count >= 3 || chars > 18 || pause || punct { flush(until: rel.start) }
            }
            current.append(rel)
        }
        flush(until: nil)
        return groups
    }

    // MARK: Render

    static func render(_ spec: ClipSpec, to output: URL, progress: @escaping @Sendable (Double) -> Void) async throws {
        let asset = AVURLAsset(url: spec.source)
        // Keep the clip inside the file: AI-picked ends can overshoot the last frame by a fraction of a second.
        var spec = spec
        let total = try await asset.load(.duration).seconds
        if total.isFinite {
            spec.end = min(spec.end, total - 0.05)
            spec.start = max(0, min(spec.start, spec.end - 1))
        }
        let range = CMTimeRange(start: CMTime(seconds: spec.start, preferredTimescale: 600),
                                duration: CMTime(seconds: spec.duration, preferredTimescale: 600))
        let comp = AVMutableComposition()
        let clipRange = CMTimeRange(start: .zero, duration: range.duration)

        var audioTrack: AVMutableCompositionTrack?
        if let src = try await asset.loadTracks(withMediaType: .audio).first {
            audioTrack = comp.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
            do { try audioTrack?.insertTimeRange(range, of: src, at: .zero) } catch { throw ClipError.exportFailed("audio insert: \(error)") }
        }

        // Video source: the real picture, or a plain canvas for audio-only recordings (an "audiogram").
        var canvasAsset: AVURLAsset?
        let videoSource: AVAssetTrack
        var frame: (Double, CGFloat) -> CGAffineTransform = { _, _ in .identity }
        if spec.hasVideo, let src = try await asset.loadTracks(withMediaType: .video).first {
            videoSource = src
            let natural = try await src.load(.naturalSize)
            let preferred = try await src.load(.preferredTransform)
            let shown = CGRect(origin: .zero, size: natural).applying(preferred)
            let scale = size.height / abs(shown.height)
            let scaledWidth = abs(shown.width) * scale
            let canvas = size
            frame = { cropX, zoom in
                let tx = scaledWidth > canvas.width ? -(scaledWidth - canvas.width) * cropX : (canvas.width - scaledWidth) / 2
                var t = preferred
                    .concatenating(CGAffineTransform(translationX: -shown.minX, y: -shown.minY))
                    .concatenating(CGAffineTransform(scaleX: scale, y: scale))
                    .concatenating(CGAffineTransform(translationX: tx, y: 0))
                if zoom != 1 {
                    t = t.concatenating(CGAffineTransform(translationX: -canvas.width / 2, y: -canvas.height / 2))
                        .concatenating(CGAffineTransform(scaleX: zoom, y: zoom))
                        .concatenating(CGAffineTransform(translationX: canvas.width / 2, y: canvas.height / 2))
                }
                return t
            }
        } else {
            // The asset must outlive the insert below: a track only weakly references its asset.
            canvasAsset = AVURLAsset(url: try await canvasVideo())
            guard let src = try await canvasAsset?.loadTracks(withMediaType: .video).first else {
                throw ClipError.noVideo
            }
            videoSource = src
        }
        guard let videoTrack = comp.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) else {
            throw ClipError.noVideo
        }
        if spec.hasVideo {
            do { try videoTrack.insertTimeRange(range, of: videoSource, at: .zero) } catch { throw ClipError.exportFailed("video insert: \(error)") }
        } else {
            let canvasDuration = try await videoSource.load(.timeRange).duration
            do { try videoTrack.insertTimeRange(CMTimeRange(start: .zero, duration: canvasDuration), of: videoSource, at: .zero) }
            catch { throw ClipError.exportFailed("canvas insert \(canvasDuration.seconds)s: \(error)") }
            videoTrack.scaleTimeRange(CMTimeRange(start: .zero, duration: canvasDuration), toDuration: range.duration)
        }

        // Framing: the virtual camera path (pans and cuts) combined with jump zooms.
        let layerInstruction = AVMutableVideoCompositionLayerInstruction(assetTrack: videoTrack)
        for (i, p) in cameraPoints(spec).enumerated() {
            let transform = frame(p.x, p.zoom)
            let time = CMTime(seconds: p.t, preferredTimescale: 600)
            if i == 0 || p.jump {
                layerInstruction.setTransform(transform, at: time)
            } else if let prev = p.previous {
                let from = frame(prev.x, prev.zoom)
                if from != transform {
                    layerInstruction.setTransformRamp(fromStart: from, toEnd: transform,
                                                      timeRange: CMTimeRange(start: CMTime(seconds: prev.t, preferredTimescale: 600), end: time))
                }
            }
        }
        if spec.fade {
            layerInstruction.setOpacityRamp(fromStartOpacity: 0, toEndOpacity: 1,
                                            timeRange: CMTimeRange(start: .zero, duration: CMTime(seconds: 0.3, preferredTimescale: 600)))
            layerInstruction.setOpacityRamp(fromStartOpacity: 1, toEndOpacity: 0,
                                            timeRange: CMTimeRange(start: CMTime(seconds: spec.duration - 0.35, preferredTimescale: 600),
                                                                   duration: CMTime(seconds: 0.35, preferredTimescale: 600)))
        }
        let instruction = AVMutableVideoCompositionInstruction()
        instruction.timeRange = clipRange
        instruction.layerInstructions = [layerInstruction]

        let videoComposition = AVMutableVideoComposition()
        videoComposition.renderSize = size
        videoComposition.frameDuration = CMTime(value: 1, timescale: 30)
        videoComposition.instructions = [instruction]
        videoComposition.animationTool = overlay(spec)

        var audioMix: AVMutableAudioMix?
        if spec.fade, let audioTrack {
            let params = AVMutableAudioMixInputParameters(track: audioTrack)
            params.setVolumeRamp(fromStartVolume: 0, toEndVolume: 1,
                                 timeRange: CMTimeRange(start: .zero, duration: CMTime(seconds: 0.25, preferredTimescale: 600)))
            params.setVolumeRamp(fromStartVolume: 1, toEndVolume: 0,
                                 timeRange: CMTimeRange(start: CMTime(seconds: spec.duration - 0.35, preferredTimescale: 600),
                                                        duration: CMTime(seconds: 0.35, preferredTimescale: 600)))
            audioMix = AVMutableAudioMix()
            audioMix?.inputParameters = [params]
        }

        try? FileManager.default.removeItem(at: output)
        guard let session = AVAssetExportSession(asset: comp, presetName: AVAssetExportPresetHighestQuality) else {
            throw ClipError.exportFailed("Не удалось начать экспорт")
        }
        session.videoComposition = videoComposition
        session.audioMix = audioMix
        session.outputURL = output
        session.outputFileType = .mp4
        session.shouldOptimizeForNetworkUse = true

        let poll = Task {
            while !Task.isCancelled {
                progress(Double(session.progress))
                try? await Task.sleep(for: .milliseconds(200))
            }
        }
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            session.exportAsynchronously { cont.resume() }
        }
        poll.cancel()
        _ = canvasAsset
        if session.status != .completed {
            throw ClipError.exportFailed((session.error as NSError?).map { "\($0.localizedDescription) [\($0.domain) \($0.code) \($0.userInfo[NSUnderlyingErrorKey] ?? "")]" } ?? "Экспорт не завершён")
        }
        progress(1)
    }

    private static func smoothstep(_ x: Double) -> Double { let c = min(1, max(0, x)); return c * c * (3 - 2 * c) }

    /// Camera zoom at time t (seconds from clip start). Continuous everywhere except on cuts.
    static func zoom(_ spec: ClipSpec, at t: Double) -> CGFloat {
        guard spec.hasVideo else { return 1 }
        switch spec.zoomStyle {
        case .none:
            return 1
        case .smooth:
            // A slow push-in across each shot; it restarts only where the picture cuts anyway.
            let cuts = (spec.cropPath ?? []).filter(\.cut).map(\.t)
            let start = cuts.last { $0 <= t } ?? 0
            let end = cuts.first { $0 > t } ?? spec.duration
            let length = max(0.5, end - start)
            let amount = 0.07 * min(1, length / 6)          // short shots barely move
            return CGFloat(1 + amount * smoothstep((t - start) / length))
        case .accents:
            // Gentle punch-ins on new sentences: 0.3 s in, hold, 0.6 s back out.
            var zoom = 1.0
            for a in accentTimes(spec) where t >= a && t < a + 2.4 {
                let d = t - a
                let level = d < 0.3 ? smoothstep(d / 0.3) : d < 1.8 ? 1 : 1 - smoothstep((d - 1.8) / 0.6)
                zoom = max(zoom, 1 + 0.1 * level)
            }
            return CGFloat(zoom)
        }
    }

    /// Sentence starts, at least 4 s apart, in clip time.
    static func accentTimes(_ spec: ClipSpec) -> [Double] {
        var times: [Double] = []
        var previousEndsSentence = true
        for w in spec.words where w.start >= spec.start && w.start < spec.end - 2.5 {
            let t = w.start - spec.start
            if previousEndsSentence, t > 0.8, times.last.map({ t - $0 >= 4 }) ?? true { times.append(t) }
            previousEndsSentence = w.text.trimmingCharacters(in: .whitespaces).last.map { ".!?…".contains($0) } ?? false
        }
        return times
    }

    private struct CameraPoint { let t: Double; let x: Double; let zoom: CGFloat; let jump: Bool; var previous: (t: Double, x: Double, zoom: CGFloat)? }

    /// Samples the camera every 0.2 s (so eased pans survive linear ramps) plus every cut and zoom change.
    private static func cameraPoints(_ spec: ClipSpec) -> [CameraPoint] {
        let path = spec.cropPath ?? [CropKey(t: 0, x: spec.cropX, cut: false)]
        let cuts = Set(path.filter(\.cut).map { ($0.t * 1000).rounded() / 1000 })
        // 0.1 s samples: eased pans and zooms stay smooth after AVFoundation's linear ramps between them.
        let times = Set(stride(from: 0.0, to: spec.duration, by: 0.1).map { ($0 * 1000).rounded() / 1000 })
            .union(cuts).filter { $0 >= 0 && $0 < spec.duration }.sorted()
        var points: [CameraPoint] = []
        for t in times {
            let jump = cuts.contains(t)
            let x = CropPath.value(path, at: jump ? t + 0.0005 : t)
            let prev = points.last.map { ($0.t, $0.x, $0.zoom) }
            points.append(CameraPoint(t: t, x: x, zoom: zoom(spec, at: t + 0.0005), jump: jump, previous: prev))
        }
        return points
    }

    // MARK: Overlay (captions + title)

    private static func overlay(_ spec: ClipSpec) -> AVVideoCompositionCoreAnimationTool {
        let parent = CALayer()
        parent.frame = CGRect(origin: .zero, size: size)
        let videoLayer = CALayer()
        videoLayer.frame = parent.frame
        parent.addSublayer(videoLayer)

        if !spec.hasVideo {
            let bg = CAGradientLayer()
            bg.frame = parent.frame
            bg.colors = [NSColor(red: 0.16, green: 0.10, blue: 0.42, alpha: 1).cgColor,
                         NSColor(red: 0.05, green: 0.32, blue: 0.52, alpha: 1).cgColor]
            bg.startPoint = CGPoint(x: 0, y: 1)
            bg.endPoint = CGPoint(x: 1, y: 0)
            parent.addSublayer(bg)
            // Soft pulsing waveform glyph so the audiogram isn't static.
            let glyph = CALayer()
            glyph.frame = CGRect(x: (size.width - 360) / 2, y: size.height * 0.52, width: 360, height: 360)
            if let symbol = NSImage(systemSymbolName: "waveform", accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 260, weight: .semibold).applying(.init(paletteColors: [.white]))) {
                glyph.contents = symbol.cgImage(forProposedRect: nil, context: nil, hints: nil)
                glyph.contentsGravity = .resizeAspect
                glyph.opacity = 0.22
            }
            let pulse = CABasicAnimation(keyPath: "transform.scale")
            pulse.fromValue = 0.92
            pulse.toValue = 1.08
            pulse.duration = 0.9
            pulse.autoreverses = true
            pulse.repeatCount = .greatestFiniteMagnitude
            pulse.beginTime = AVCoreAnimationBeginTimeAtZero
            glyph.add(pulse, forKey: nil)
            parent.addSublayer(glyph)
        }

        let baseY = spec.position == .lower ? size.height * 0.22 : size.height * 0.44
        for group in captionGroups(spec) {
            if spec.style == .karaoke {
                // One layer per spoken word, each showing the whole line with that word lit up.
                for (i, w) in group.words.enumerated() {
                    let until = i + 1 < group.words.count ? group.words[i + 1].start : group.end
                    let layer = captionLayer(group, active: i, spec: spec, y: baseY)
                    show(layer, from: w.start, to: until, pop: i == 0)
                    parent.addSublayer(layer)
                }
            } else {
                let layer = captionLayer(group, active: nil, spec: spec, y: baseY)
                show(layer, from: group.start, to: group.end, pop: true)
                parent.addSublayer(layer)
            }
        }

        if spec.showTitle, !spec.title.trimmingCharacters(in: .whitespaces).isEmpty {
            let title = titleLayer(spec.title)
            title.opacity = 0
            let fade = CAKeyframeAnimation(keyPath: "opacity")
            fade.values = [0, 1, 1, 0]
            fade.keyTimes = [0, 0.08, 0.88, 1]
            fade.duration = min(3.5, spec.duration)
            fade.beginTime = AVCoreAnimationBeginTimeAtZero
            fade.isRemovedOnCompletion = true
            title.add(fade, forKey: nil)
            parent.addSublayer(title)
        }
        return AVVideoCompositionCoreAnimationTool(postProcessingAsVideoLayer: videoLayer, in: parent)
    }

    private static func show(_ layer: CALayer, from: Double, to: Double, pop: Bool) {
        layer.opacity = 0
        let begin = AVCoreAnimationBeginTimeAtZero + max(0, from)
        let visible = CABasicAnimation(keyPath: "opacity")
        visible.fromValue = 1
        visible.toValue = 1
        visible.beginTime = begin
        visible.duration = max(0.05, to - from)
        visible.isRemovedOnCompletion = true
        layer.add(visible, forKey: "visible")
        if pop {
            let scale = CABasicAnimation(keyPath: "transform.scale")
            scale.fromValue = 0.82
            scale.toValue = 1
            scale.duration = 0.12
            scale.beginTime = begin
            scale.isRemovedOnCompletion = true
            layer.add(scale, forKey: "pop")
        }
    }

    static func captionAttributes(_ style: SubtitleStyle, scale: Double, active: Bool) -> [NSAttributedString.Key: Any] {
        let para = NSMutableParagraphStyle()
        para.alignment = .center
        para.lineBreakMode = .byWordWrapping
        var attrs: [NSAttributedString.Key: Any] = [.paragraphStyle: para]
        switch style {
        case .karaoke, .bold:
            attrs[.font] = NSFont.systemFont(ofSize: 84 * scale, weight: .black)
            attrs[.foregroundColor] = active ? NSColor(red: 1, green: 0.84, blue: 0.04, alpha: 1) : NSColor.white
        case .neon:
            attrs[.font] = NSFont.systemFont(ofSize: 80 * scale, weight: .heavy)
            attrs[.foregroundColor] = NSColor(red: 0.55, green: 0.95, blue: 1, alpha: 1)
            let glow = NSShadow()
            glow.shadowColor = NSColor(red: 0.1, green: 0.8, blue: 1, alpha: 1)
            glow.shadowBlurRadius = 22
            attrs[.shadow] = glow
        case .minimal:
            attrs[.font] = NSFont.systemFont(ofSize: 64 * scale, weight: .semibold)
            attrs[.foregroundColor] = NSColor.white
        }
        return attrs
    }

    private static func captionLayer(_ group: CaptionGroup, active: Int?, spec: ClipSpec, y: CGFloat) -> CALayer {
        let text = NSMutableAttributedString()
        for (i, w) in group.words.enumerated() {
            if i > 0 { text.append(NSAttributedString(string: " ", attributes: captionAttributes(spec.style, scale: spec.textScale, active: false))) }
            text.append(NSAttributedString(string: w.text, attributes: captionAttributes(spec.style, scale: spec.textScale, active: i == active)))
        }
        let maxWidth = size.width - 120
        let bounds = text.boundingRect(with: CGSize(width: maxWidth, height: 1000), options: [.usesLineFragmentOrigin, .usesFontLeading])
        let pad: CGFloat = spec.style == .minimal ? 28 : 24      // room for strokes and glow
        let width = spec.style == .minimal ? ceil(bounds.width) + 56 : maxWidth
        let height = ceil(bounds.height) + pad * 2
        let layer = CALayer()
        layer.frame = CGRect(x: (size.width - width) / 2, y: y, width: width, height: height)
        layer.contents = textImage(text, size: layer.frame.size, inset: CGSize(width: spec.style == .minimal ? 28 : 0, height: pad),
                                   background: spec.style == .minimal ? NSColor.black.withAlphaComponent(0.55) : nil, cornerRadius: 22,
                                   outline: spec.style == .karaoke || spec.style == .bold)
        return layer
    }

    private static func titleLayer(_ title: String) -> CALayer {
        let para = NSMutableParagraphStyle()
        para.alignment = .center
        let text = NSAttributedString(string: title, attributes: [
            .font: NSFont.systemFont(ofSize: 64, weight: .heavy), .foregroundColor: NSColor.black, .paragraphStyle: para,
        ])
        let bounds = text.boundingRect(with: CGSize(width: size.width - 200, height: 600), options: [.usesLineFragmentOrigin])
        let w = ceil(bounds.width) + 80, h = ceil(bounds.height) + 48
        let box = CALayer()
        box.frame = CGRect(x: (size.width - w) / 2, y: size.height - 300 - h, width: w, height: h)
        box.contents = textImage(text, size: box.frame.size, inset: CGSize(width: 40, height: 24), background: .white, cornerRadius: 28)
        box.shadowOpacity = 0.35
        box.shadowRadius = 18
        return box
    }

    /// Text drawn into a bitmap. CATextLayer doesn't render inside AVFoundation exports on macOS, images always do.
    private static func textImage(_ text: NSAttributedString, size: CGSize, inset: CGSize,
                                  background: NSColor?, cornerRadius: CGFloat, outline: Bool = false) -> CGImage? {
        let scale: CGFloat = 1
        guard let ctx = CGContext(data: nil, width: Int(size.width * scale), height: Int(size.height * scale), bitsPerComponent: 8,
                                  bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.scaleBy(x: scale, y: scale)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        if let background {
            background.setFill()
            NSBezierPath(roundedRect: CGRect(origin: .zero, size: size), xRadius: cornerRadius, yRadius: cornerRadius).fill()
        }
        let rect = CGRect(x: inset.width, y: inset.height, width: size.width - inset.width * 2, height: size.height - inset.height * 2)
        if outline {
            // A thick black outline and soft shadow drawn underneath, then clean fill on top — the classic Shorts look.
            let stroke = NSMutableAttributedString(attributedString: text)
            let all = NSRange(location: 0, length: stroke.length)
            let shadow = NSShadow()
            shadow.shadowColor = NSColor.black.withAlphaComponent(0.6)
            shadow.shadowOffset = CGSize(width: 0, height: -6)
            shadow.shadowBlurRadius = 10
            stroke.addAttributes([.strokeColor: NSColor.black, .strokeWidth: 16, .shadow: shadow], range: all)
            stroke.draw(with: rect, options: [.usesLineFragmentOrigin, .usesFontLeading])
        }
        text.draw(with: rect, options: [.usesLineFragmentOrigin, .usesFontLeading])
        NSGraphicsContext.restoreGraphicsState()
        return ctx.makeImage()
    }

    /// A tiny 1080×1920 clip that audio-only renders stretch underneath their overlay.
    private static func canvasVideo() async throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("murmur-canvas-1080x1920.mp4")
        if FileManager.default.fileExists(atPath: url.path) { return url }
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 1080, AVVideoHeightKey: 1920,
        ])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey as String: 1080,
            kCVPixelBufferHeightKey as String: 1920,
        ])
        writer.add(input)
        writer.startWriting()
        writer.startSession(atSourceTime: .zero)
        var buffer: CVPixelBuffer?
        CVPixelBufferCreate(nil, 1080, 1920, kCVPixelFormatType_32BGRA, nil, &buffer)
        guard let buffer else { throw ClipError.noVideo }
        CVPixelBufferLockBaseAddress(buffer, [])
        memset(CVPixelBufferGetBaseAddress(buffer), 0, CVPixelBufferGetDataSize(buffer))
        CVPixelBufferUnlockBaseAddress(buffer, [])
        for frame in 0..<30 {
            while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(5)) }
            adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: 30))
        }
        input.markAsFinished()
        await writer.finishWriting()
        return url
    }
}

enum ClipError: LocalizedError {
    case noVideo
    case exportFailed(String)

    var errorDescription: String? {
        switch self {
        case .noVideo: "Не удалось подготовить видеодорожку."
        case .exportFailed(let m): m
        }
    }
}
