import SwiftUI

/// "Обзор": the recording at a glance — summary, key points, tasks, chapters, who talked how much, clip moments.
struct OverviewTab: View {
    let transcript: Transcript
    let player: PlayerController
    let onOpenClip: (Highlight?) -> Void
    let onOpenTranscript: () -> Void

    @Environment(Library.self) private var library
    @State private var ai = AIEngine.shared

    var body: some View {
        let t = transcript
        VStack(alignment: .leading, spacing: Theme.Space.l) {
            if t.status.isActive {
                PipelineView(transcript: t)
            } else if let p = t.analysisProgress {
                analyzing(p)
            } else if let a = t.analysis {
                summary(a)
                if !a.keyPoints.isEmpty || !a.actionItems.isEmpty {
                    HStack(alignment: .top, spacing: Theme.Space.l) {
                        if !a.keyPoints.isEmpty { list("Главное", icon: "lightbulb", items: a.keyPoints, check: false) }
                        if !a.actionItems.isEmpty { list("Задачи и договорённости", icon: "checklist", items: a.actionItems, check: true) }
                    }
                }
                if !a.chapters.isEmpty { chapters(a.chapters) }
                if t.hasSpeakers { SpeakerShare(transcript: t) }
                if !a.highlights.isEmpty { moments(a.highlights) }
                if !a.ads.isEmpty { AdsBanner(transcript: t) }
            } else if t.status == .done {
                if ai.isReady {
                    cta(t)
                } else {
                    AISetupCard()
                }
                if t.hasSpeakers { SpeakerShare(transcript: t) }
            }
        }
    }

    private func analyzing(_ p: Double) -> some View {
        HStack(spacing: Theme.Space.m) {
            ProgressRing(progress: p, lineWidth: 3).frame(width: 26, height: 26)
            VStack(alignment: .leading, spacing: 2) {
                Text("ИИ разбирает запись · \(Int(p * 100))%").font(.headline)
                Text("Сводка, главы, задачи, реклама и лучшие моменты для клипов").font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
            Button("Остановить") { library.cancelAnalysis(transcript.id) }
        }
        .card()
    }

    private func cta(_ t: Transcript) -> some View {
        HStack(spacing: Theme.Space.m) {
            Image(systemName: "sparkles").font(.title2).foregroundStyle(Theme.accent)
            VStack(alignment: .leading, spacing: 2) {
                Text("Разобрать запись с ИИ").font(.headline)
                Text(t.analysisError ?? "Сводка, главы, задачи, поиск рекламы и моменты для клипов — локально, без интернета")
                    .font(.callout)
                    .foregroundStyle(t.analysisError == nil ? AnyShapeStyle(.secondary) : AnyShapeStyle(.orange))
            }
            Spacer()
            Button("Разобрать") { library.analyze(t.id) }
                .buttonStyle(.borderedProminent).tint(Theme.accent).controlSize(.large)
        }
        .card()
    }

    private func summary(_ a: Analysis) -> some View {
        VStack(alignment: .leading, spacing: Theme.Space.m) {
            HStack {
                SectionTitle(text: "Кратко", icon: "sparkles")
                Spacer()
                Button { Exporter.copy(a.summary) } label: { Image(systemName: "doc.on.doc") }
                    .buttonStyle(.borderless).help("Скопировать сводку")
                Button { library.analyze(transcript.id) } label: { Image(systemName: "arrow.clockwise") }
                    .buttonStyle(.borderless).help("Разобрать заново").disabled(!ai.isReady)
            }
            Text(a.summary).font(.system(size: 16)).lineSpacing(5).textSelection(.enabled)
        }
        .card()
    }

    private func list(_ title: String, icon: String, items: [String], check: Bool) -> some View {
        VStack(alignment: .leading, spacing: Theme.Space.s) {
            SectionTitle(text: title, icon: icon)
            ForEach(items, id: \.self) { item in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: check ? "circle" : "circle.fill")
                        .font(.system(size: check ? 11 : 5))
                        .foregroundStyle(check ? AnyShapeStyle(.green) : AnyShapeStyle(.secondary))
                    Text(item).textSelection(.enabled)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .card()
    }

    private func chapters(_ chapters: [Chapter]) -> some View {
        ChapterList(chapters: chapters, player: player, duration: transcript.duration ?? 0)
    }

    private func moments(_ highlights: [Highlight]) -> some View {
        VStack(alignment: .leading, spacing: Theme.Space.s) {
            HStack {
                SectionTitle(text: "Моменты для Shorts и Reels", icon: "film.stack")
                Spacer()
                Button("Открыть редактор") { onOpenClip(nil) }.buttonStyle(.borderless).font(.callout)
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: Theme.Space.m) {
                    ForEach(highlights) { h in
                        Button { onOpenClip(h) } label: {
                            VStack(alignment: .leading, spacing: 6) {
                                HStack {
                                    Text("🔥 \(h.score)").font(.caption.weight(.bold)).foregroundStyle(h.score >= 8 ? .orange : .secondary)
                                    Spacer()
                                    Text("\(Format.time(h.start)) · \(Int(h.end - h.start)) с").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                                }
                                Text(h.hook.isEmpty ? h.title : h.hook).font(.callout.weight(.semibold)).lineLimit(2)
                                    .multilineTextAlignment(.leading)
                                Text(h.title).font(.caption).foregroundStyle(.secondary).lineLimit(2).multilineTextAlignment(.leading)
                                Spacer(minLength: 0)
                            }
                            .padding(Theme.Space.m)
                            .frame(width: 210, height: 112, alignment: .topLeading)
                            .background(RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous).fill(.background.tertiary))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .card()
    }
}

/// Clickable chapter list; the only part of the overview that follows playback, so only it re-renders on player ticks.
struct ChapterList: View {
    let chapters: [Chapter]
    let player: PlayerController
    let duration: Double

    var body: some View {
        let current = chapters.lastIndex { $0.start <= player.currentTime + 0.5 }
        VStack(alignment: .leading, spacing: Theme.Space.s) {
            HStack {
                SectionTitle(text: "Главы", icon: "list.bullet.indent")
                Spacer()
                Button {
                    var list = chapters
                    if list.first.map({ $0.start > 1 }) ?? false { list.insert(Chapter(start: 0, title: "Начало"), at: 0) }
                    Exporter.copy(list.map { "\(Format.time($0.start, alwaysHours: duration >= 3600)) \($0.title)" }.joined(separator: "\n"))
                } label: { Label("Таймкоды для YouTube", systemImage: "doc.on.doc").font(.caption) }
                    .buttonStyle(.borderless)
            }
            ForEach(Array(chapters.enumerated()), id: \.offset) { i, c in
                Button { player.seek(to: c.start, play: true) } label: {
                    HStack(spacing: Theme.Space.m) {
                        Text(Format.time(c.start))
                            .font(.callout.monospacedDigit())
                            .foregroundStyle(i == current ? .white : Theme.accent)
                            .padding(.horizontal, 8).padding(.vertical, 3)
                            .background(Capsule().fill(i == current ? AnyShapeStyle(Theme.accent) : AnyShapeStyle(Theme.accent.opacity(0.12))))
                        Text(c.title).font(.body.weight(i == current ? .semibold : .regular))
                        Spacer()
                        Image(systemName: "play.fill").font(.caption).foregroundStyle(.tertiary)
                    }
                    .padding(.vertical, 4)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .card()
    }
}

/// How much each person talked.
struct SpeakerShare: View {
    let transcript: Transcript

    var body: some View {
        let t = transcript
        let totals = Dictionary(grouping: t.segments.filter { $0.speaker != nil }, by: { $0.speaker! })
            .mapValues { $0.reduce(0) { $0 + ($1.end - $1.start) } }
        let sum = max(1, totals.values.reduce(0, +))
        VStack(alignment: .leading, spacing: Theme.Space.s) {
            SectionTitle(text: "Кто сколько говорил", icon: "person.2")
            GeometryReader { geo in
                HStack(spacing: 2) {
                    ForEach(totals.keys.sorted(), id: \.self) { sp in
                        Rectangle().fill(Theme.speakerColor(sp)).frame(width: max(2, geo.size.width * (totals[sp]! / sum) - 2))
                    }
                }
                .clipShape(Capsule())
            }
            .frame(height: 10)
            HStack(spacing: Theme.Space.l) {
                ForEach(totals.keys.sorted(), id: \.self) { sp in
                    HStack(spacing: 6) {
                        Circle().fill(Theme.speakerColor(sp)).frame(width: 8, height: 8)
                        Text(t.speakerName(sp)).font(.callout)
                        Text("\(Int((totals[sp]! / sum * 100).rounded()))% · \(Format.duration(totals[sp]!))")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                }
            }
        }
        .card()
    }
}

/// One progress line for the whole pipeline: preparing → transcribing → speakers → AI.
struct PipelineView: View {
    let transcript: Transcript
    @Environment(Library.self) private var library

    private struct Step { let title: String; let icon: String }

    private var steps: [Step] {
        var s = [Step(title: "Подготовка", icon: "waveform.badge.magnifyingglass"), Step(title: "Расшифровка", icon: "text.bubble")]
        if transcript.options.diarize { s.append(Step(title: "Спикеры", icon: "person.2")) }
        if UserDefaults.standard.object(forKey: Keys.autoAnalyze) as? Bool ?? true, AIEngine.shared.isReady {
            s.append(Step(title: "ИИ-разбор", icon: "sparkles"))
        }
        return s
    }

    private var currentStep: Int {
        switch transcript.status {
        case .queued, .preparing: 0
        case .transcribing: 1
        case .diarizing: 2
        default: steps.count - 1
        }
    }

    var body: some View {
        let t = transcript
        VStack(alignment: .leading, spacing: Theme.Space.m) {
            HStack(spacing: 0) {
                ForEach(Array(steps.enumerated()), id: \.offset) { i, step in
                    HStack(spacing: 6) {
                        ZStack {
                            Circle().fill(i < currentStep ? AnyShapeStyle(Color.green) : i == currentStep ? AnyShapeStyle(Theme.accent) : AnyShapeStyle(.quaternary))
                                .frame(width: 26, height: 26)
                            Image(systemName: i < currentStep ? "checkmark" : step.icon)
                                .font(.system(size: 11, weight: .bold))
                                .foregroundStyle(i <= currentStep ? .white : .secondary)
                                .symbolEffect(.pulse, isActive: i == currentStep)
                        }
                        Text(step.title).font(.callout.weight(i == currentStep ? .semibold : .regular))
                            .foregroundStyle(i <= currentStep ? .primary : .secondary)
                    }
                    if i < steps.count - 1 {
                        Rectangle().fill(i < currentStep ? AnyShapeStyle(Color.green) : AnyShapeStyle(.quaternary))
                            .frame(height: 2).frame(maxWidth: .infinity).padding(.horizontal, 8)
                    }
                }
            }
            if t.status == .queued {
                Text("В очереди — начнётся после текущего файла").font(.callout).foregroundStyle(.secondary)
            } else if t.status == .transcribing || t.status == .diarizing {
                ProgressView(value: t.progress).tint(Theme.accent)
            }
            HStack {
                Text(detail(t)).font(.callout).foregroundStyle(.secondary).monospacedDigit()
                Spacer()
                Button("Отменить", role: .cancel) { library.cancel(t.id) }
            }
        }
        .card()
    }

    private func detail(_ t: Transcript) -> String {
        switch t.status {
        case .queued: return ""
        case .preparing: return "Загружаю модель и звук…"
        case .diarizing: return "Определяю, кто и когда говорит · \(Int(t.progress * 100))%"
        case .transcribing:
            guard let started = t.startedAt, t.progress > 0.03 else { return "Расшифровка · \(Int(t.progress * 100))%" }
            let elapsed = Date().timeIntervalSince(started)
            return "\(Int(t.progress * 100))% · осталось примерно \(Format.duration(elapsed / t.progress - elapsed))"
        default: return ""
        }
    }
}
