import AVFoundation
import SwiftUI

/// Short-form clip editor: AI-picked moments on the left, a live 9:16 preview in the middle, styling on the right.
struct ClipEditor: View {
    let transcriptID: UUID
    var embedded = false
    var initialSelection: UUID?

    @Environment(Library.self) private var library
    @Environment(\.dismiss) private var dismiss

    @State private var selected: UUID?
    @State private var preview = ClipPreview()
    @State private var exporting: [UUID: Double] = [:]
    @State private var exported: [UUID: URL] = [:]
    @State private var exportError: String?

    @AppStorage("clip.style") private var style: SubtitleStyle = .karaoke
    @AppStorage("clip.position") private var position: SubtitlePosition = .lower
    @AppStorage("clip.textScale") private var textScale = 1.0
    @AppStorage("clip.fade") private var fade = true
    @AppStorage("clip.zoomStyle") private var zoomStyle: ZoomStyle = .smooth
    @AppStorage("clip.showTitle") private var showTitle = true
    @State private var cropX = 0.5
    @State private var cropPath: [CropKey]?
    @State private var framing: FramingState = .idle
    @AppStorage("clip.follow") private var follow = true

    enum FramingState { case idle, analyzing, tracking, noFaces }

    private var transcript: Transcript? { library.transcript(transcriptID) }
    private var highlights: [Highlight] { transcript?.analysis?.highlights ?? [] }
    private var current: Highlight? { highlights.first { $0.id == selected } ?? highlights.first }

    var body: some View {
        VStack(spacing: 0) {
            if !embedded {
                HStack {
                    Label("Клипы для Shorts, Reels и TikTok", systemImage: "film.stack").font(.headline)
                    Spacer()
                    if let e = exportError { Text(e).foregroundStyle(.orange).font(.callout).lineLimit(1) }
                    Button("Готово") { preview.stop(); dismiss() }.keyboardShortcut(.cancelAction)
                }
                .padding(14)
                Divider()
            } else if let e = exportError {
                Label(e, systemImage: "exclamationmark.triangle").foregroundStyle(.orange).font(.callout).padding(8)
            }
            HStack(spacing: 0) {
                clipList.frame(width: embedded ? 220 : 270)
                Divider()
                if let t = transcript, let h = current {
                    previewPane(t, h).frame(maxWidth: .infinity)
                    Divider()
                    controls(t, h).frame(width: embedded ? 290 : 320)
                } else {
                    emptyState.frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
        .frame(minWidth: embedded ? nil : 1180, minHeight: embedded ? nil : 760)
        .onAppear {
            if let initialSelection { selected = initialSelection }
            reload()
        }
        .onChange(of: selected) { _, _ in reload() }
        .onDisappear { preview.stop() }
    }

    // MARK: List

    private var clipList: some View {
        VStack(spacing: 0) {
            List(selection: $selected) {
                ForEach(highlights) { h in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(h.hook.isEmpty ? h.title : h.hook).font(.body.weight(.semibold)).lineLimit(2)
                            Spacer()
                            Text("🔥 \(h.score)").font(.caption.weight(.bold)).foregroundStyle(h.score >= 8 ? .orange : .secondary)
                        }
                        Text(h.title).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                        HStack(spacing: 6) {
                            Text("\(Format.time(h.start)) · \(Int(h.end - h.start)) с").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                            if let p = exporting[h.id] { ProgressView(value: p).frame(width: 60) }
                            if exported[h.id] != nil { Image(systemName: "checkmark.circle.fill").foregroundStyle(.green).font(.caption) }
                        }
                    }
                    .padding(.vertical, 4)
                    .tag(h.id)
                    .contextMenu { Button("Удалить клип", role: .destructive) { remove(h) } }
                }
            }
            .listStyle(.sidebar)
            Divider()
            VStack(spacing: 8) {
                Button { addManual() } label: { Label("Свой клип с текущего места", systemImage: "plus").frame(maxWidth: .infinity) }
                Button { exportAll() } label: { Label("Экспортировать все", systemImage: "square.and.arrow.down.on.square").frame(maxWidth: .infinity) }
                    .disabled(highlights.isEmpty || !exporting.isEmpty)
            }
            .padding(12)
        }
    }

    private var emptyState: some View {
        VStack(spacing: 14) {
            Image(systemName: "film.stack").font(.system(size: 44)).foregroundStyle(Theme.gradient)
            Text("Пока нет клипов").font(.title3.weight(.semibold))
            Text("ИИ найдёт самые цепляющие моменты записи — или создайте клип вручную.")
                .foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 360)
            HStack {
                if AIEngine.shared.isReady {
                    Button("Найти моменты с ИИ") { library.analyze(transcriptID) }
                        .buttonStyle(.borderedProminent).tint(Theme.accent)
                        .disabled(transcript?.analysisProgress != nil)
                }
                Button("Создать вручную") { addManual() }
            }
            if let p = transcript?.analysisProgress { ProgressView(value: p).frame(width: 220) }
        }
    }

    // MARK: Preview

    private func previewPane(_ t: Transcript, _ h: Highlight) -> some View {
        let spec = makeSpec(t, h)
        return VStack(spacing: 14) {
            GeometryReader { geo in
                let height = min(geo.size.height, geo.size.width * 16 / 9)
                let width = height * 9 / 16
                ZStack {
                    if t.hasVideo {
                        CroppedPlayerView(player: preview.player, aspect: preview.aspect,
                                          cropX: follow && cropPath != nil ? CropPath.value(cropPath!, at: preview.time) : cropX,
                                          zoom: ClipRenderer.zoom(spec, at: preview.time))
                            .frame(width: width, height: height)
                    } else {
                        LinearGradient(colors: [Color(red: 0.16, green: 0.10, blue: 0.42), Color(red: 0.05, green: 0.32, blue: 0.52)],
                                       startPoint: .topLeading, endPoint: .bottomTrailing)
                        Image(systemName: "waveform").font(.system(size: 70)).foregroundStyle(.white.opacity(0.2))
                            .offset(y: -height * 0.12)
                    }
                    CaptionOverlay(preview: preview, spec: spec, height: height)
                }
                .frame(width: width, height: height)
                .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                .shadow(color: .black.opacity(0.35), radius: 16, y: 8)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            HStack(spacing: 14) {
                Button { preview.toggle() } label: {
                    Image(systemName: preview.isPlaying ? "pause.fill" : "play.fill")
                        .foregroundStyle(.white).frame(width: 34, height: 34).background(Circle().fill(Theme.gradient))
                }
                .buttonStyle(.plain)
                .keyboardShortcut(.space, modifiers: [])
                Text("\(Format.time(preview.time)) / \(Format.time(spec.duration))").font(.callout.monospacedDigit()).foregroundStyle(.secondary)
            }
        }
        .padding(20)
    }

    // MARK: Controls

    private func controls(_ t: Transcript, _ h: Highlight) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                group("Заголовок") {
                    TextField("Цепляющий заголовок", text: binding(h, \.hook), axis: .vertical)
                        .textFieldStyle(.roundedBorder).lineLimit(1...3)
                    Toggle("Показывать первые 3 секунды", isOn: $showTitle)
                }
                group("Отрезок") {
                    trimRow("Начало", value: h.start) { d in change(h) { $0.start = max(0, min($0.end - 5, $0.start + d)) } }
                    trimRow("Конец", value: h.end) { d in change(h) { $0.end = max($0.start + 5, min(t.duration ?? $0.end + 1, $0.end + d)) } }
                    Text("Длительность \(Int(h.end - h.start)) с · лучше всего заходят 20–45 с")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if t.hasVideo {
                    group("Кадр") {
                        Toggle(isOn: $follow) {
                            Text("Следить за говорящим")
                            Text("Ведёт лицо, переключается на того, кто говорит, не уходит на руки и фон")
                        }
                        HStack(spacing: 6) {
                            switch framing {
                            case .analyzing: ProgressView().controlSize(.mini); Text("Анализирую кадр…")
                            case .tracking:
                                Image(systemName: "person.crop.rectangle").foregroundStyle(.green)
                                Text("Слежение готово · \(cutCount) \(cutCount == 1 ? "переключение" : "переключений") между людьми")
                            case .noFaces: Image(systemName: "eye.slash"); Text("Лиц не найдено — кадр по самому заметному объекту")
                            case .idle: EmptyView()
                            }
                        }
                        .font(.caption).foregroundStyle(.secondary)
                        if !follow || cropPath == nil {
                            HStack {
                                Image(systemName: "arrow.left").foregroundStyle(.secondary)
                                Slider(value: $cropX, in: 0...1)
                                Image(systemName: "arrow.right").foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                group("Субтитры") {
                    LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                        ForEach(SubtitleStyle.allCases) { s in
                            Button { style = s } label: { StyleTile(style: s, selected: style == s) }.buttonStyle(.plain)
                        }
                    }
                    Picker("Положение", selection: $position) {
                        Text("Внизу").tag(SubtitlePosition.lower)
                        Text("По центру").tag(SubtitlePosition.middle)
                    }
                    .pickerStyle(.segmented)
                    HStack {
                        Text("Размер")
                        Slider(value: $textScale, in: 0.7...1.4)
                    }
                }
                group("Эффекты") {
                    Toggle("Плавное появление и затухание", isOn: $fade)
                    if t.hasVideo {
                        Text("Камера").font(.callout)
                        Picker("Камера", selection: $zoomStyle) {
                            ForEach(ZoomStyle.allCases) { Text($0.title).tag($0) }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        Text(zoomStyle == .smooth ? "Медленное незаметное приближение, сброс только на склейках"
                             : zoomStyle == .accents ? "Мягкий наезд на начале фраз" : "Камера без приближения")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                Button { export([h]) } label: {
                    Label(exporting[h.id] != nil ? "Экспорт… \(Int((exporting[h.id] ?? 0) * 100))%" : "Экспорт MP4 · 1080×1920",
                          systemImage: "square.and.arrow.down")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent).tint(Theme.accent).controlSize(.large)
                .disabled(exporting[h.id] != nil)
                if let url = exported[h.id] {
                    Button { NSWorkspace.shared.activateFileViewerSelecting([url]) } label: {
                        Label("Показать в Finder", systemImage: "folder").frame(maxWidth: .infinity)
                    }
                }
            }
            .padding(16)
        }
    }

    private func group<C: View>(_ title: String, @ViewBuilder content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
            content()
        }
    }

    private func trimRow(_ label: String, value: Double, nudge: @escaping (Double) -> Void) -> some View {
        HStack {
            Text(label).frame(width: 60, alignment: .leading)
            Text(Format.time(value)).font(.body.monospacedDigit())
            Text(String(format: ".%d", Int((value * 10).truncatingRemainder(dividingBy: 10)))).foregroundStyle(.secondary).font(.caption.monospacedDigit())
            Spacer()
            Button("−1") { nudge(-1) }.help("На секунду раньше")
            Button("−.2") { nudge(-0.2) }.help("На 0,2 с раньше")
            Button("+.2") { nudge(0.2) }.help("На 0,2 с позже")
            Button("+1") { nudge(1) }.help("На секунду позже")
        }
        .controlSize(.small)
    }

    // MARK: Actions

    private func makeSpec(_ t: Transcript, _ h: Highlight) -> ClipSpec {
        ClipSpec(source: t.sourceURL, hasVideo: t.hasVideo, start: h.start, end: h.end, words: words(t, h.start, h.end),
                 cropX: cropX, cropPath: follow ? cropPath : nil, style: style, position: position, textScale: textScale, title: h.hook,
                 showTitle: showTitle, fade: fade, zoomStyle: zoomStyle)
    }

    /// Word timings for the range; segments without them get evenly spread words.
    private func words(_ t: Transcript, _ start: Double, _ end: Double) -> [Word] {
        t.visibleSegments.filter { $0.end > start && $0.start < end }.flatMap { s -> [Word] in
            if let w = s.words { return w }
            let parts = s.text.split(separator: " ")
            let step = (s.end - s.start) / Double(max(1, parts.count))
            return parts.enumerated().map { Word(text: " " + $0.element, start: s.start + Double($0.offset) * step,
                                                 end: s.start + Double($0.offset + 1) * step) }
        }
    }

    private func reload() {
        guard let t = transcript, let h = current else { return }
        if selected == nil { selected = h.id }
        preview.load(t.sourceURL, start: h.start, end: h.end)
        guard t.hasVideo else { return }
        cropPath = nil
        framing = .analyzing
        Task {
            let path = await Reframer.plan(source: t.sourceURL, start: h.start, end: h.end)
            guard current?.id == h.id else { return }
            cropPath = path
            cropX = path?.first?.x ?? 0.5
            framing = path == nil ? .noFaces : .tracking
        }
    }

    private var cutCount: Int { cropPath?.filter(\.cut).count ?? 0 }

    private func binding(_ h: Highlight, _ key: WritableKeyPath<Highlight, String>) -> Binding<String> {
        Binding(get: { highlights.first { $0.id == h.id }?[keyPath: key] ?? "" },
                set: { v in change(h) { $0[keyPath: key] = v } })
    }

    private func change(_ h: Highlight, _ body: (inout Highlight) -> Void) {
        library.update(transcriptID, save: true) { t in
            guard let i = t.analysis?.highlights.firstIndex(where: { $0.id == h.id }) else { return }
            body(&t.analysis!.highlights[i])
        }
        if let fresh = highlights.first(where: { $0.id == h.id }), fresh.start != h.start || fresh.end != h.end {
            preview.setRange(fresh.start, fresh.end)
        }
    }

    private func addManual() {
        guard let t = transcript else { return }
        let start = max(0, preview.absoluteTime ?? 0)
        let h = Highlight(start: start, end: min(start + 30, t.duration ?? start + 30), title: "Свой клип", hook: "", score: 5)
        library.update(transcriptID, save: true) { t in
            if t.analysis == nil { t.analysis = Analysis() }
            t.analysis!.highlights.insert(h, at: 0)
        }
        selected = h.id
    }

    private func remove(_ h: Highlight) {
        library.update(transcriptID, save: true) { $0.analysis?.highlights.removeAll { $0.id == h.id } }
        if selected == h.id { selected = highlights.first?.id }
    }

    private func exportAll() { export(highlights) }

    private func export(_ items: [Highlight]) {
        guard let t = transcript else { return }
        exportError = nil
        let specs = items.map { ($0.id, makeSpec(t, $0), $0.hook.isEmpty ? $0.title : $0.hook) }
        for (id, _, _) in specs { exporting[id] = 0 }
        Task {
            for (id, spec, name) in specs {
                let safe = name.replacingOccurrences(of: "/", with: "-").prefix(60)
                let url = AppPaths.clips.appendingPathComponent("\(t.title.prefix(40)) — \(safe).mp4")
                do {
                    try await ClipRenderer.render(spec, to: url) { p in
                        DispatchQueue.main.async { exporting[id] = p }
                    }
                    exported[id] = url
                } catch {
                    exportError = error.localizedDescription
                }
                exporting[id] = nil
            }
        }
    }
}

/// Preview player looping inside the clip range; only the caption overlay re-renders on its ticks.
@MainActor @Observable
final class ClipPreview {
    let player = AVPlayer()
    private(set) var time: Double = 0          // relative to clip start
    private(set) var isPlaying = false
    private(set) var aspect: Double = 16.0 / 9.0
    @ObservationIgnored private var start: Double = 0
    @ObservationIgnored private var end: Double = 0
    @ObservationIgnored private var observer: Any?
    @ObservationIgnored private var url: URL?

    var zoomed: Bool { Int(time / 3.5) % 2 == 1 }
    var absoluteTime: Double? { url == nil ? nil : start + time }

    func load(_ url: URL, start: Double, end: Double) {
        if url != self.url {
            self.url = url
            let asset = AVURLAsset(url: url)
            player.replaceCurrentItem(with: AVPlayerItem(asset: asset))
            Task {
                if let track = try? await asset.loadTracks(withMediaType: .video).first,
                   let size = try? await track.load(.naturalSize), let t = try? await track.load(.preferredTransform) {
                    let r = CGRect(origin: .zero, size: size).applying(t)
                    if r.height > 0 { aspect = abs(r.width / r.height) }
                }
            }
        }
        setRange(start, end)
        if observer == nil {
            observer = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 30), queue: .main) { [weak self] t in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    let abs = t.seconds
                    if abs >= self.end { self.player.seek(to: CMTime(seconds: self.start, preferredTimescale: 600)) }
                    self.time = max(0, abs - self.start)
                }
            }
        }
    }

    func setRange(_ s: Double, _ e: Double) {
        start = s
        end = e
        player.seek(to: CMTime(seconds: s, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        time = 0
    }

    func toggle() {
        if isPlaying { player.pause() } else { player.play() }
        isPlaying.toggle()
    }

    func stop() {
        player.pause()
        isPlaying = false
    }
}

private struct CaptionOverlay: View {
    let preview: ClipPreview
    let spec: ClipSpec
    let height: CGFloat

    var body: some View {
        let scale = height / ClipRenderer.size.height
        let groups = ClipRenderer.captionGroups(spec)
        let t = preview.time
        ZStack {
            if spec.showTitle, !spec.title.isEmpty, t < 3.5 {
                Text(spec.title)
                    .font(.system(size: 64 * scale, weight: .heavy))
                    .foregroundStyle(.black)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 40 * scale).padding(.vertical, 24 * scale)
                    .background(RoundedRectangle(cornerRadius: 28 * scale).fill(.white))
                    .frame(maxWidth: height * 9 / 16 - 100 * scale)
                    .frame(maxHeight: .infinity, alignment: .top)
                    .padding(.top, 300 * scale)
            }
            if let g = groups.last(where: { $0.start <= t && t < $0.end }) {
                caption(g, t: t, scale: scale)
                    .frame(maxHeight: .infinity, alignment: .bottom)
                    .padding(.bottom, (spec.position == .lower ? 0.22 : 0.44) * height)
            }
        }
    }

    private func caption(_ g: CaptionGroup, t: Double, scale: CGFloat) -> some View {
        var text = AttributedString()
        let active = g.words.lastIndex { $0.start <= t }
        for (i, w) in g.words.enumerated() {
            if i > 0 { text += AttributedString(" ") }
            var part = AttributedString(w.text)
            if spec.style == .karaoke, i == active { part.foregroundColor = Color(red: 1, green: 0.84, blue: 0.04) }
            text += part
        }
        let size: CGFloat = (spec.style == .minimal ? 64 : spec.style == .neon ? 80 : 84) * spec.textScale * scale
        let weight: Font.Weight = spec.style == .minimal ? .semibold : spec.style == .neon ? .heavy : .black
        let base = spec.style == .neon ? Color(red: 0.55, green: 0.95, blue: 1) : .white
        return Text(text)
            .font(.system(size: size, weight: weight))
            .foregroundStyle(base)
            .multilineTextAlignment(.center)
            .shadow(color: spec.style == .neon ? Color(red: 0.1, green: 0.8, blue: 1) : .black,
                    radius: spec.style == .neon ? 10 * scale : 0, x: spec.style == .neon ? 0 : 3 * scale, y: spec.style == .neon ? 0 : 3 * scale)
            .padding(.horizontal, spec.style == .minimal ? 28 * scale : 0)
            .padding(.vertical, spec.style == .minimal ? 14 * scale : 0)
            .background { if spec.style == .minimal { RoundedRectangle(cornerRadius: 22 * scale).fill(.black.opacity(0.55)) } }
            .padding(.horizontal, 60 * scale)
    }
}

private struct StyleTile: View {
    let style: SubtitleStyle
    let selected: Bool

    var body: some View {
        VStack(spacing: 6) {
            ZStack {
                RoundedRectangle(cornerRadius: 10).fill(Color.black.opacity(0.85))
                sample
            }
            .frame(height: 54)
            Text(style.title).font(.caption)
        }
        .padding(6)
        .background(RoundedRectangle(cornerRadius: 12).strokeBorder(selected ? Theme.accent : Color.clear, lineWidth: 2))
    }

    @ViewBuilder
    private var sample: some View {
        switch style {
        case .karaoke:
            (Text("ВОТ ").foregroundStyle(.white) + Text("ЭТО").foregroundStyle(Color(red: 1, green: 0.84, blue: 0.04)))
                .font(.system(size: 15, weight: .black))
        case .bold:
            Text("ВОТ ЭТО").font(.system(size: 15, weight: .black)).foregroundStyle(.white).shadow(color: .black, radius: 0, x: 1.5, y: 1.5)
        case .neon:
            Text("Вот это").font(.system(size: 15, weight: .heavy)).foregroundStyle(Color(red: 0.55, green: 0.95, blue: 1))
                .shadow(color: Color(red: 0.1, green: 0.8, blue: 1), radius: 5)
        case .minimal:
            Text("Вот это").font(.system(size: 13, weight: .semibold)).foregroundStyle(.white)
                .padding(.horizontal, 8).padding(.vertical, 3).background(RoundedRectangle(cornerRadius: 6).fill(.white.opacity(0.2)))
        }
    }
}

/// Video framed exactly like the export: scaled to fill the height, shifted horizontally by `cropX`, clipped to the view.
private struct CroppedPlayerView: NSViewRepresentable {
    let player: AVPlayer
    let aspect: Double
    let cropX: Double
    let zoom: CGFloat

    final class View: NSView {
        let playerLayer = AVPlayerLayer()
        var aspect = 16.0 / 9.0, cropX = 0.5, zoom: CGFloat = 1

        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            layer?.masksToBounds = true
            layer?.backgroundColor = NSColor.black.cgColor
            playerLayer.videoGravity = .resizeAspect
            layer?.addSublayer(playerLayer)
        }
        required init?(coder: NSCoder) { fatalError() }

        override func layout() {
            super.layout()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            let h = bounds.height
            let w = h * aspect
            let x = w > bounds.width ? -(w - bounds.width) * cropX : (bounds.width - w) / 2
            playerLayer.frame = CGRect(x: x, y: 0, width: w, height: h)
            playerLayer.setAffineTransform(CGAffineTransform(scaleX: zoom, y: zoom))
            CATransaction.commit()
        }
    }

    func makeNSView(context: Context) -> View {
        let v = View()
        v.playerLayer.player = player
        return v
    }

    func updateNSView(_ v: View, context: Context) {
        v.aspect = aspect
        v.cropX = cropX
        v.zoom = zoom
        v.needsLayout = true
    }
}

struct PlayerLayerView: NSViewRepresentable {
    let player: AVPlayer

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        let layer = AVPlayerLayer(player: player)
        layer.videoGravity = .resizeAspect
        view.layer = layer
        view.wantsLayer = true
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        (nsView.layer as? AVPlayerLayer)?.player = player
    }
}
