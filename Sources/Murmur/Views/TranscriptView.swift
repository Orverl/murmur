import AVFoundation
import SwiftUI

struct TranscriptView: View {
    let id: UUID

    enum Mode: String, CaseIterable { case segments = "Сегменты", speakers = "Спикеры", text = "Текст" }
    enum Tab: String, CaseIterable { case overview = "Обзор", transcript = "Расшифровка", clips = "Клипы" }

    @Environment(Library.self) private var library
    @State private var player = PlayerController()
    @State private var query = ""
    @State private var mode: Mode = .segments
    @AppStorage(Keys.followPlayback) private var follow = true
    @AppStorage(Keys.openTab) private var openTab = "smart"
    @State private var showAssistant = false
    @State private var tab: Tab = .transcript
    @State private var clipToOpen: UUID?
    @State private var wave: WaveData?
    @State private var showTranslation = false
    @State private var editingTitle = false
    @AppStorage(Keys.textSize) private var textSize = 15.0

    var body: some View {
        if let t = library.transcript(id) {
            let current = t.status == .done ? player.activeIndex.flatMap { t.segments[safe: $0] } : nil
            let blocks = self.blocks(t)
            VStack(spacing: 0) {
                switch tab {
                case .overview:
                    ScrollView {
                        VStack(alignment: .leading, spacing: 18) {
                            header(t)
                            OverviewTab(transcript: t, player: player,
                                        onOpenClip: { h in clipToOpen = h?.id; tab = .clips },
                                        onOpenTranscript: { tab = .transcript })
                        }
                        .padding(.horizontal, Theme.Space.page)
                        .padding(.vertical, 28)
                        .frame(maxWidth: 920)
                        .frame(maxWidth: .infinity)
                    }
                case .transcript:
                    transcriptPane(t, current: current, blocks: blocks)
                case .clips:
                    ClipEditor(transcriptID: id, embedded: true, initialSelection: clipToOpen)
                }
                if tab != .clips, t.status == .done, t.sourceExists {
                    PlayerBar(player: player, follow: $follow, wave: wave)
                }
            }
            .searchable(text: $query, placement: .toolbar, prompt: "Поиск в тексте")
            .toolbar { toolbar(t) }
            .inspector(isPresented: $showAssistant) {
                ChatPanel(id: id, player: player)
                    .inspectorColumnWidth(min: 320, ideal: 380, max: 560)
            }
            .navigationTitle("")
            .onAppear {
                player.load(t.sourceURL)
                player.segmentStarts = t.segments.map(\.start)
                tab = openTab == "transcript" ? .transcript : openTab == "overview" ? .overview
                    : (t.analysis != nil ? .overview : .transcript)
            }
            .task(id: waveKey(t)) {
                guard t.status == .done, t.sourceExists, let peaks = await Waveform.peaks(for: t.sourceURL, id: t.id) else { return }
                wave = WaveData(peaks: peaks, transcript: t)
            }
            .onChange(of: t.status) { _, s in
                if s == .done {
                    player.load(t.sourceURL)
                    player.segmentStarts = t.segments.map(\.start)
                }
            }
            .onDisappear { player.stop() }
        }
    }

    private func waveKey(_ t: Transcript) -> String {
        "\(t.status.rawValue)-\(t.segments.count)-\(t.analysis?.chapters.count ?? -1)-\(t.analysis?.ads.count ?? -1)-\(t.speakers.count)"
    }

    private func transcriptPane(_ t: Transcript, current: Segment?, blocks: [Block]) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    header(t)
                    if t.hasVideo, t.status == .done, t.sourceExists {
                        // Our own AVPlayerLayer view: SwiftUI's VideoPlayer crashes at launch on this macOS.
                        PlayerLayerView(player: player.player)
                            .background(Color.black)
                            .frame(height: 300)
                            .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.large, style: .continuous))
                            .onTapGesture { player.toggle() }
                    }
                    statusCard(t)
                    if t.status == .done {
                        if !(t.analysis?.ads.isEmpty ?? true) { AdsBanner(transcript: t) }
                        if let p = t.translationProgress {
                            HStack(spacing: 10) {
                                ProgressView(value: p).tint(Theme.accent).frame(width: 160)
                                Text("Перевожу на \(t.translationLanguage ?? "")… \(Int(p * 100))%")
                                    .font(.callout).foregroundStyle(.secondary)
                                Spacer()
                                Button("Остановить") { library.cancelTranslation(id) }.buttonStyle(.borderless)
                            }
                        }
                        viewModeBar(t)
                    }
                    content(t, current: current, blocks: blocks)
                }
                .padding(.horizontal, Theme.Space.page)
                .padding(.vertical, 28)
                .frame(maxWidth: 920)
                .frame(maxWidth: .infinity)
            }
            .onChange(of: current?.id) { _, newID in
                guard follow, player.isPlaying, let newID, query.isEmpty else { return }
                let target = usesBlocks(t) ? blocks.first { $0.segments.contains { $0.id == newID } }?.id : newID
                guard let target else { return }
                withAnimation(.easeInOut(duration: 0.35)) { proxy.scrollTo(target, anchor: .center) }
            }
            .onChange(of: t.segments.count) { _, _ in
                // Keep the newest live segment in view while transcribing.
                guard t.status == .transcribing, let last = t.segments.last else { return }
                withAnimation { proxy.scrollTo(last.id, anchor: .bottom) }
            }
        }
    }

    /// Reading mode switch and translation toggle, sitting right above the text they affect.
    private func viewModeBar(_ t: Transcript) -> some View {
        HStack(spacing: Theme.Space.m) {
            Picker("Вид", selection: $mode) {
                ForEach(Mode.allCases.filter { $0 != .speakers || t.hasSpeakers }, id: \.self) { Text($0.rawValue) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            .focusable(false)
            if t.translationLanguage != nil {
                Toggle(isOn: $showTranslation) { Label("Перевод: \(t.translationLanguage ?? "")", systemImage: "translate") }
                    .toggleStyle(.button)
                    .controlSize(.small)
            }
            Spacer()
        }
    }

    // MARK: Header

    private func header(_ t: Transcript) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            if editingTitle {
                TextField("Название", text: Binding(
                    get: { t.title },
                    set: { v in library.update(id) { $0.title = v } }
                ))
                .textFieldStyle(.plain)
                .font(.system(size: 28, weight: .bold, design: .rounded))
                .onSubmit { editingTitle = false; if let t = library.transcript(id) { library.save(t) } }
            } else {
                Text(t.title)
                    .font(.system(size: 28, weight: .bold, design: .rounded))
                    .textSelection(.enabled)
                    .onTapGesture(count: 2) { editingTitle = true }
                    .help("Двойной клик — переименовать")
            }
            FlowChips(t: t)
            if t.hasSpeakers, mode == .speakers {
                HStack(spacing: 8) {
                    ForEach(t.speakers, id: \.self) { sp in
                        SpeakerLabel(transcriptID: id, speaker: sp, style: .chip)
                    }
                }
            }
            if let notice = t.notice {
                Label(notice, systemImage: "info.circle").font(.callout).foregroundStyle(.secondary)
            }
        }
    }

    // MARK: Status

    @ViewBuilder
    private func statusCard(_ t: Transcript) -> some View {
        switch t.status {
        case .queued, .preparing, .transcribing, .diarizing:
            PipelineView(transcript: t)
        case .failed, .cancelled:
            HStack(spacing: 12) {
                Image(systemName: t.status == .failed ? "exclamationmark.triangle.fill" : "stop.circle.fill")
                    .font(.title2)
                    .foregroundStyle(t.status == .failed ? .orange : .secondary)
                VStack(alignment: .leading, spacing: 2) {
                    Text(t.status == .failed ? "Не получилось расшифровать" : "Расшифровка отменена").font(.headline)
                    if let e = t.errorMessage { Text(e).font(.callout).foregroundStyle(.secondary) }
                }
                Spacer()
                Button("Повторить") { library.retry(id, options: .current()) }
                    .buttonStyle(.borderedProminent)
                    .tint(Theme.accent)
                    .disabled(!t.sourceExists)
            }
            .padding(16)
            .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(.background.secondary))
        case .done:
            if !t.sourceExists {
                Label("Исходный файл перемещён или удалён — плеер недоступен", systemImage: "exclamationmark.circle")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func showsProgress(_ t: Transcript) -> Bool {
        t.status == .transcribing || (t.status == .diarizing && t.progress > 0)
    }

    private func statusTitle(_ t: Transcript) -> String {
        switch t.status {
        case .queued: "В очереди"
        case .preparing: "Загрузка модели и звука…"
        case .diarizing: "Разделение по спикерам · \(Int(t.progress * 100))%"
        default: "Расшифровка · \(Int(t.progress * 100))%"
        }
    }

    private func eta(_ t: Transcript) -> String {
        if t.status == .diarizing { return "Определяю, кто и когда говорит…" }
        guard t.status == .transcribing, let started = t.startedAt, t.progress > 0.03 else {
            return "Подготовка…"
        }
        let elapsed = Date().timeIntervalSince(started)
        let left = elapsed / t.progress - elapsed
        return "Осталось примерно \(Format.duration(left))"
    }

    // MARK: Content

    struct Block: Identifiable {
        let id: UUID          // first segment's id, stable across renders
        let speaker: Int?
        let segments: [Segment]
        let text: TimedText
    }

    private func filtered(_ t: Transcript) -> [Segment] {
        var segs = t.visibleSegments
        if showTranslation, t.translationLanguage != nil {
            segs = segs.map { s in
                guard let tr = s.translation else { return s }
                var c = s
                c.text = tr
                c.words = nil
                return c
            }
        }
        return query.isEmpty ? segs : segs.filter { $0.text.localizedCaseInsensitiveContains(query) }
    }

    /// Ids of the first segment of every AI chapter, so a chapter title can be drawn above it.
    private func chapterStarts(_ t: Transcript) -> [UUID: String] {
        guard let chapters = t.analysis?.chapters, !chapters.isEmpty else { return [:] }
        var out: [UUID: String] = [:]
        for c in chapters {
            if let s = t.segments.first(where: { $0.start >= c.start - 0.5 }) { out[s.id] = c.title }
        }
        return out
    }

    private func usesBlocks(_ t: Transcript) -> Bool {
        t.status == .done && (mode == .text || (mode == .speakers && t.hasSpeakers))
    }

    /// Speaker turns or reading paragraphs. Built once per render, which now happens only when
    /// the playing segment changes — not on every player tick.
    private func blocks(_ t: Transcript) -> [Block] {
        guard usesBlocks(t) else { return [] }
        var groups: [[Segment]] = []
        var current: [Segment] = []
        for s in filtered(t) {
            if let last = current.last {
                let split = mode == .speakers
                    ? s.speaker != last.speaker
                    : (s.start - last.end > 1.5 || current.count >= 6)
                if split { groups.append(current); current = [] }
            }
            current.append(s)
        }
        if !current.isEmpty { groups.append(current) }
        return groups.map {
            Block(id: $0[0].id, speaker: mode == .speakers ? $0[0].speaker : nil, segments: $0,
                  text: TimedText(segments: $0, isAd: t.isAd))
        }
    }

    @ViewBuilder
    private func content(_ t: Transcript, current: Segment?, blocks: [Block]) -> some View {
        let segments = filtered(t)
        let canSeek = t.status == .done && t.sourceExists
        let chapters = chapterStarts(t)
        if t.status == .done, t.segments.isEmpty {
            ContentUnavailableView("Речь не найдена", systemImage: "waveform.slash",
                                   description: Text("В записи не удалось распознать слов"))
        } else if !query.isEmpty, segments.isEmpty {
            ContentUnavailableView.search(text: query)
        } else if !usesBlocks(t) {
            LazyVStack(alignment: .leading, spacing: 2) {
                ForEach(segments) { s in
                    let isCurrent = s.id == current?.id
                    if let title = chapters[s.id] { ChapterHeader(title: title, time: s.start) }
                    SegmentRow(segment: s, isCurrent: isCurrent, player: isCurrent ? player : nil,
                               query: query, textSize: textSize, isAd: t.isAd(s), canSeek: canSeek) { time in
                        player.seek(to: time, play: true)
                    }
                    .id(s.id)
                }
            }
        } else if mode == .speakers {
            // Dialogue: one block per speaker turn.
            LazyVStack(alignment: .leading, spacing: 18) {
                ForEach(blocks) { block in
                    let isCurrent = block.segments.contains { $0.id == current?.id }
                    if let s = block.segments.first(where: { chapters[$0.id] != nil }), let title = chapters[s.id] {
                        ChapterHeader(title: title, time: s.start)
                    }
                    HStack(alignment: .top, spacing: 12) {
                        Capsule().fill(Theme.speakerColor(block.speaker ?? 0)).frame(width: 3)
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 8) {
                                if let sp = block.speaker { SpeakerLabel(transcriptID: id, speaker: sp, style: .header) }
                                Button(Format.time(block.segments[0].start)) { player.seek(to: block.segments[0].start, play: true) }
                                    .buttonStyle(.plain)
                                    .font(.system(size: 12, design: .monospaced))
                                    .foregroundStyle(.secondary)
                                    .disabled(!canSeek)
                            }
                            blockText(block, isCurrent: isCurrent)
                        }
                    }
                    .id(block.id)
                    .contextMenu { playFromHere(block.segments[0].start, enabled: canSeek) }
                }
            }
        } else {
            // Plain reading text: paragraphs only, no speakers, no timestamps.
            LazyVStack(alignment: .leading, spacing: 14) {
                ForEach(blocks) { block in
                    if let s = block.segments.first(where: { chapters[$0.id] != nil }), let title = chapters[s.id] {
                        ChapterHeader(title: title, time: s.start)
                    }
                    blockText(block, isCurrent: block.segments.contains { $0.id == current?.id })
                        .id(block.id)
                        .contextMenu { playFromHere(block.segments[0].start, enabled: canSeek) }
                }
            }
        }
    }

    @ViewBuilder
    private func blockText(_ block: Block, isCurrent: Bool) -> some View {
        if isCurrent {
            LiveWordText(text: block.text, player: player, query: query, fontSize: textSize)
        } else {
            WordText(text: block.text, query: query, fontSize: textSize)
        }
    }

    private func playFromHere(_ time: Double, enabled: Bool) -> some View {
        Button("Воспроизвести отсюда", systemImage: "play.fill") { player.seek(to: time, play: true) }
            .disabled(!enabled)
    }

    // MARK: Toolbar

    @ToolbarContentBuilder
    private func toolbar(_ t: Transcript) -> some ToolbarContent {
        ToolbarItem(placement: .principal) {
            Picker("Раздел", selection: $tab) {
                ForEach(Tab.allCases, id: \.self) { Text($0.rawValue) }
            }
            .pickerStyle(.segmented)
            .frame(width: 300)
            .focusable(false)   // space must reach the play button, not flip this picker
            .disabled(t.status != .done)
        }
        ToolbarItemGroup(placement: .primaryAction) {
            Menu {
                if t.translationLanguage != nil {
                    Toggle("Показывать перевод (\(t.translationLanguage ?? ""))", isOn: $showTranslation)
                    Divider()
                }
                Section("Перевести ИИ на…") {
                    ForEach(Translator.languages, id: \.self) { lang in
                        Button(lang) { library.translate(id, to: lang); showTranslation = true }
                    }
                }
            } label: {
                Label("Перевод", systemImage: "translate")
            }
            .help("ИИ-перевод с сохранением таймкодов — для чтения и субтитров")
            .disabled(t.status != .done || !AIEngine.shared.isReady || t.translationProgress != nil)

            Menu {
                Button("Крупнее", systemImage: "textformat.size.larger") { textSize = min(24, textSize + 1) }
                    .keyboardShortcut("+")
                Button("Мельче", systemImage: "textformat.size.smaller") { textSize = max(11, textSize - 1) }
                    .keyboardShortcut("-")
            } label: {
                Label("Размер текста", systemImage: "textformat.size")
            }
            .help("Размер текста")

            Button {
                switch mode {
                case .segments: Exporter.copy(Exporter.render(t, as: .txtTimed))
                case .speakers: Exporter.copy(t.dialogText)
                case .text: Exporter.copy(Exporter.render(t, as: .txt))
                }
            } label: {
                Label("Скопировать", systemImage: "doc.on.doc")
            }
            .help("Скопировать весь текст")
            .disabled(t.segments.isEmpty)

            Menu {
                ForEach(ExportFormat.allCases.filter {
                    ($0 != .dialog || t.hasSpeakers) && ($0 != .srtTranslated || t.translationLanguage != nil)
                }) { f in
                    Button(f.title, systemImage: f.icon) { Exporter.save(t, as: f) }
                }
            } label: {
                Label("Экспорт", systemImage: "square.and.arrow.up")
            }
            .help("Экспорт")
            .disabled(t.status != .done)

            Button { tab = .clips } label: { EmptyView() }
                .keyboardShortcut("k", modifiers: [.command, .shift])
                .frame(width: 0).opacity(0)
                .disabled(t.status != .done)

            Button { showAssistant.toggle() } label: {
                Label("Чат с записью", systemImage: "sparkles")
            }
            .help("Вопросы по записи — ответы со ссылками на моменты · ⌘J")
            .keyboardShortcut("j")
            .disabled(t.status != .done)
        }
    }
}

private struct FlowChips: View {
    let t: Transcript

    var body: some View {
        HStack(spacing: 8) {
            Chip(icon: "calendar", text: t.createdAt.formatted(date: .abbreviated, time: .shortened))
            if let d = t.duration { Chip(icon: "clock", text: Format.duration(d)) }
            if let lang = t.detectedLanguage ?? (t.options.language == "auto" ? nil : t.options.language) {
                Chip(icon: "globe", text: Languages.name(lang))
            }
            Chip(icon: "cpu", text: ModelCatalog.model(t.options.modelID)?.name ?? t.options.modelID)
            if let speed = t.speedFactor {
                Chip(icon: "bolt.fill", text: String(format: "×%.0f скорость", speed), tint: Theme.accent)
                    .help("Расшифровано в \(Int(speed)) раз быстрее длительности записи")
            }
        }
        .lineLimit(1)
    }
}

struct SegmentRow: View {
    let segment: Segment
    let isCurrent: Bool
    let player: PlayerController?
    let query: String
    let textSize: Double
    var isAd = false
    let canSeek: Bool
    let onSeek: (Double) -> Void

    @State private var hovering = false

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            Button { onSeek(segment.start) } label: {
                Text(Format.time(segment.start))
                    .font(.system(size: 12, weight: .medium, design: .monospaced))
                    .foregroundStyle(isCurrent ? .white : (hovering && canSeek ? Theme.accent : .secondary))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(isCurrent ? AnyShapeStyle(Theme.gradient) : AnyShapeStyle(.quaternary.opacity(0.6))))
            }
            .buttonStyle(.plain)
            .disabled(!canSeek)
            .help(canSeek ? "Воспроизвести с этого места" : "")
            // Centre the pill on the first line of text.
            .padding(.top, max(0, (textSize * 1.25 - 20) / 2))

            Group {
                let timed = TimedText(segments: [segment], isAd: { _ in isAd })
                if let player {
                    LiveWordText(text: timed, player: player, query: query, fontSize: textSize)
                } else {
                    WordText(text: timed, query: query, fontSize: textSize)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 8)
        .padding(.horizontal, 12)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(isCurrent ? AnyShapeStyle(Theme.accent.opacity(0.10))
                                : AnyShapeStyle(hovering ? Color.primary.opacity(0.04) : .clear))
        )
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.2), value: isCurrent)
        .contextMenu {
            Button("Воспроизвести отсюда", systemImage: "play.fill") { onSeek(segment.start) }
                .disabled(!canSeek)
        }
    }
}

struct ChapterHeader: View {
    let title: String
    let time: Double

    var body: some View {
        HStack(spacing: 8) {
            Text(title).font(.title3.weight(.semibold))
            Text(Format.time(time)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            Rectangle().fill(.quaternary).frame(height: 1)
        }
        .padding(.top, 14)
        .padding(.bottom, 4)
        .padding(.horizontal, 12)
    }
}

/// Speaker name with its colour; click to rename (the new name applies across the whole transcript).
struct SpeakerLabel: View {
    enum Style { case header, chip }

    let transcriptID: UUID
    let speaker: Int
    let style: Style

    @Environment(Library.self) private var library
    @State private var editing = false
    @State private var draft = ""

    var body: some View {
        let name = library.transcript(transcriptID)?.speakerName(speaker) ?? "Спикер \(speaker + 1)"
        Button {
            draft = library.transcript(transcriptID)?.speakerNames?[String(speaker)] ?? ""
            editing = true
        } label: {
            HStack(spacing: 6) {
                Circle().fill(Theme.speakerColor(speaker)).frame(width: 8, height: 8)
                Text(name)
                    .font(style == .header ? .subheadline.weight(.semibold) : .callout)
                    .foregroundStyle(style == .header ? Theme.speakerColor(speaker) : .primary)
            }
            .padding(.horizontal, style == .chip ? 10 : 0)
            .padding(.vertical, style == .chip ? 5 : 2)
            .background {
                if style == .chip { Capsule().fill(Theme.speakerColor(speaker).opacity(0.14)) }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Нажмите, чтобы переименовать")
        .popover(isPresented: $editing, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 10) {
                Text("Как зовут этого человека?").font(.headline)
                TextField("Спикер \(speaker + 1)", text: $draft)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 240)
                    .onSubmit(save)
                HStack {
                    Spacer()
                    Button("Отмена") { editing = false }
                    Button("Сохранить", action: save)
                        .buttonStyle(.borderedProminent)
                        .tint(Theme.accent)
                        .keyboardShortcut(.defaultAction)
                }
            }
            .padding(16)
        }
    }

    private func save() {
        library.renameSpeaker(transcriptID, speaker: speaker, to: draft)
        editing = false
    }
}

/// Timeline drawn as the recording's waveform: coloured by speaker, chapter ticks on top, ad zones greyed out.
/// Hover shows the time and chapter under the cursor; click or drag to seek.
struct WaveformScrubber: View {
    let wave: WaveData
    let value: Double
    let total: Double
    let onChange: (Double, Bool) -> Void
    @State private var hover: CGFloat?

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width, h = geo.size.height
            let progress = total > 0 ? min(1, max(0, value / total)) : 0
            ZStack(alignment: .topLeading) {
                Canvas { ctx, size in
                    for ad in wave.ads {
                        let rect = CGRect(x: ad.lowerBound * size.width, y: 0, width: (ad.upperBound - ad.lowerBound) * size.width, height: size.height)
                        ctx.fill(Path(roundedRect: rect, cornerRadius: 3), with: .color(.primary.opacity(0.08)))
                    }
                    let barW: CGFloat = 2, gap: CGFloat = 1
                    let count = max(1, Int(size.width / (barW + gap)))
                    for i in 0..<count {
                        let f = Double(i) / Double(count)
                        let bin = min(wave.peaks.count - 1, Int(f * Double(wave.peaks.count)))
                        let amp = CGFloat(max(0.06, wave.peaks[bin]))
                        let barH = max(2, amp * (size.height - 6))
                        let x = CGFloat(i) * (barW + gap)
                        let rect = CGRect(x: x, y: (size.height - barH) / 2, width: barW, height: barH)
                        let inAd = wave.ads.contains { $0.contains(f) }
                        let base: Color = inAd ? .gray : wave.speakers[bin].map(Theme.speakerColor) ?? Theme.accent
                        ctx.fill(Path(roundedRect: rect, cornerRadius: 1), with: .color(base.opacity(f <= progress ? 1 : 0.32)))
                    }
                    for c in wave.chapters {
                        let x = c.fraction * size.width
                        ctx.fill(Path(CGRect(x: x - 0.5, y: 0, width: 1, height: size.height)), with: .color(.primary.opacity(0.35)))
                    }
                    let px = progress * size.width
                    ctx.fill(Path(CGRect(x: px - 1, y: 0, width: 2, height: size.height)), with: .color(.primary))
                }
                if let hover {
                    let f = Double(hover / w)
                    let chapter = wave.chapters.last { $0.fraction <= f }?.title
                    Text(chapter.map { "\(Format.time(f * total)) · \($0)" } ?? Format.time(f * total))
                        .font(.caption.weight(.medium))
                        .padding(.horizontal, 7).padding(.vertical, 3)
                        .background(Capsule().fill(.regularMaterial))
                        .fixedSize()
                        .offset(x: min(max(0, hover - 40), w - 160), y: -26)
                        .allowsHitTesting(false)
                }
            }
            .frame(width: w, height: h)
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                if case .active(let p) = phase { hover = p.x } else { hover = nil }
            }
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { onChange(Double(min(max(0, $0.location.x / w), 1)) * total, false) }
                .onEnded { onChange(Double(min(max(0, $0.location.x / w), 1)) * total, true) })
        }
        .frame(height: 34)
    }
}

/// Playback position bar: a thin track that thickens on hover, click or drag anywhere to seek.
struct Scrubber: View {
    let value: Double
    let total: Double
    let onChange: (Double, Bool) -> Void
    @State private var hovering = false

    var body: some View {
        GeometryReader { geo in
            let fraction = total > 0 ? min(max(value / total, 0), 1) : 0
            let height: CGFloat = hovering ? 8 : 5
            ZStack(alignment: .leading) {
                Capsule().fill(.primary.opacity(0.15))
                Capsule().fill(Theme.gradient).frame(width: max(height, geo.size.width * fraction))
                Circle()
                    .fill(.white)
                    .shadow(color: .black.opacity(0.3), radius: 2, y: 1)
                    .frame(width: 14, height: 14)
                    .offset(x: geo.size.width * fraction - 7)
                    .opacity(hovering ? 1 : 0)
            }
            .frame(height: height)
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { onChange(seconds(at: $0.location.x, width: geo.size.width), false) }
                .onEnded { onChange(seconds(at: $0.location.x, width: geo.size.width), true) })
            .animation(.easeOut(duration: 0.15), value: hovering)
        }
        .frame(height: 20)
        .onHover { hovering = $0 }
    }

    private func seconds(at x: CGFloat, width: CGFloat) -> Double {
        guard width > 0 else { return 0 }
        return Double(min(max(x / width, 0), 1)) * total
    }
}

struct PlayerBar: View {
    let player: PlayerController
    @Binding var follow: Bool
    var wave: WaveData?
    @State private var scrubbing: Double?

    var body: some View {
        HStack(spacing: 14) {
            Button { player.skip(-5) } label: { Image(systemName: "gobackward.5") }
                .buttonStyle(.plain)
                .accessibilityLabel("Назад на 5 секунд")
                .keyboardShortcut(.leftArrow, modifiers: [.command])
            Button { player.toggle() } label: {
                Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 36, height: 36)
                    .background(Circle().fill(Theme.gradient))
                    .contentTransition(.symbolEffect(.replace))
            }
            .buttonStyle(.plain)
            .keyboardShortcut(.space, modifiers: [])
            .accessibilityLabel(player.isPlaying ? "Пауза" : "Воспроизвести")
            Button { player.skip(5) } label: { Image(systemName: "goforward.5") }
                .buttonStyle(.plain)
                .accessibilityLabel("Вперёд на 5 секунд")
                .keyboardShortcut(.rightArrow, modifiers: [.command])

            Text(Format.time(scrubbing ?? player.currentTime))
                .font(.system(.callout, design: .monospaced))
                .foregroundStyle(.secondary)
                .frame(minWidth: 44, alignment: .trailing)
            if let wave {
                WaveformScrubber(wave: wave, value: scrubbing ?? player.currentTime, total: player.duration) { v, done in
                    scrubbing = done ? nil : v
                    if done { player.seek(to: v) }
                }
            } else {
                Scrubber(value: scrubbing ?? player.currentTime, total: player.duration) { v, done in
                    scrubbing = done ? nil : v
                    if done { player.seek(to: v) }
                }
            }
            Text(Format.time(player.duration))
                .font(.system(.callout, design: .monospaced))
                .foregroundStyle(.secondary)

            Menu {
                ForEach([0.75, 1.0, 1.25, 1.5, 1.75, 2.0], id: \.self) { r in
                    Button(rateText(Float(r))) { player.rate = Float(r) }
                }
            } label: {
                Text(rateText(player.rate)).font(.callout.monospacedDigit())
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help("Скорость воспроизведения")

            Toggle(isOn: $follow) { Image(systemName: "text.line.first.and.arrowtriangle.forward") }
                .toggleStyle(.button)
                .tint(Theme.accent)
                .help("Следовать за воспроизведением")
        }
        .font(.title3)
        .padding(.horizontal, 20)
        .padding(.vertical, 10)
        .background(.bar)
        .overlay(alignment: .top) { Divider() }
    }

    private func rateText(_ r: Float) -> String {
        r == r.rounded() ? "\(Int(r))×" : String(format: "%g×", r)
    }
}
