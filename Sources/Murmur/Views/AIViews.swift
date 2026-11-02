import SwiftUI

/// One-click setup for the local AI: shows exactly one next step depending on the engine state.
struct AISetupCard: View {
    @State private var ai = AIEngine.shared
    var compact = false

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: "sparkles")
                .font(.system(size: compact ? 20 : 28))
                .foregroundStyle(Theme.gradient)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.headline)
                Text(subtitle).font(.callout).foregroundStyle(.secondary)
                if case .downloading(let p) = ai.state {
                    ProgressView(value: p).tint(Theme.accent)
                    Text("\(Int(p * 100))%").font(.caption).foregroundStyle(.secondary).monospacedDigit()
                }
            }
            Spacer()
            action
        }
        .padding(compact ? 12 : 16)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Theme.accent.opacity(0.08)))
    }

    private var title: String {
        switch ai.state {
        case .checking: "Запускаю локальный ИИ…"
        case .notInstalled: "Включите локальный ИИ"
        case .needsModel: "Скачайте ИИ-модель"
        case .downloading: "Скачиваю модель…"
        case .ready: "ИИ готов"
        case .failed: "ИИ недоступен"
        }
    }

    private var subtitle: String {
        switch ai.state {
        case .checking: "Это пара секунд"
        case .notInstalled: "Нужен бесплатный движок Ollama. Всё работает на вашем Маке, без интернета и подписок."
        case .needsModel: modelLine + ". Скачивается один раз — дальше сводки, главы, перевод и клипы работают офлайн."
        case .downloading: "Можно продолжать работать — это в фоне"
        case .ready: "Сводки, главы, чат, перевод и клипы"
        case .failed(let e): e
        }
    }

    private var modelLine: String {
        let m = AIEngine.recommendedModels.first { $0.id == ai.model }
        return "\(m?.name ?? ai.model), \(m?.size ?? "несколько ГБ")"
    }

    @ViewBuilder
    private var action: some View {
        switch ai.state {
        case .notInstalled:
            Button("Скачать Ollama") { NSWorkspace.shared.open(URL(string: "https://ollama.com/download/mac")!) }
                .buttonStyle(.borderedProminent).tint(Theme.accent)
            Button("Проверить") { Task { await ai.prepare() } }
        case .needsModel:
            Button("Скачать") { Task { await ai.downloadModel() } }
                .buttonStyle(.borderedProminent).tint(Theme.accent).controlSize(.large)
        case .failed:
            Button("Повторить") { Task { await ai.prepare() } }
        case .checking, .downloading:
            ProgressView().controlSize(.small)
        case .ready:
            EmptyView()
        }
    }
}

/// Top-of-transcript AI overview: summary, key points, tasks, chapters and found clips.
struct OverviewCard: View {
    let transcript: Transcript
    let onSeek: (Double) -> Void
    let onOpenClips: () -> Void

    @Environment(Library.self) private var library
    @State private var ai = AIEngine.shared
    @AppStorage("overview.expanded") private var expanded = true

    var body: some View {
        let t = transcript
        if let p = t.analysisProgress {
            HStack(spacing: 12) {
                ProgressRing(progress: p, lineWidth: 3).frame(width: 22, height: 22)
                VStack(alignment: .leading, spacing: 2) {
                    Text("ИИ разбирает запись · \(Int(p * 100))%").font(.headline)
                    Text("Сводка, главы, реклама и лучшие моменты для клипов").font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Остановить") { library.cancelAnalysis(t.id) }
            }
            .padding(16)
            .background(card)
        } else if let a = t.analysis {
            VStack(alignment: .leading, spacing: 14) {
                Button { withAnimation(.snappy) { expanded.toggle() } } label: {
                    HStack {
                        Label("Обзор", systemImage: "sparkles").font(.headline).foregroundStyle(Theme.gradient)
                        Spacer()
                        Image(systemName: "chevron.down").rotationEffect(.degrees(expanded ? 0 : -90)).foregroundStyle(.secondary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                if expanded {
                    Text(a.summary).font(.system(size: 15)).lineSpacing(4).textSelection(.enabled)

                    if !a.keyPoints.isEmpty {
                        section("Главное") {
                            ForEach(a.keyPoints, id: \.self) { p in
                                Label { Text(p).textSelection(.enabled) } icon: { Image(systemName: "circle.fill").font(.system(size: 5)) }
                            }
                        }
                    }
                    if !a.actionItems.isEmpty {
                        section("Задачи и договорённости") {
                            ForEach(a.actionItems, id: \.self) { p in
                                Label { Text(p).textSelection(.enabled) } icon: { Image(systemName: "checkmark.circle").foregroundStyle(.green) }
                            }
                        }
                    }
                    if !a.chapters.isEmpty {
                        section("Главы") {
                            FlowLayout(spacing: 6) {
                                ForEach(a.chapters, id: \.self) { c in
                                    Button { onSeek(c.start) } label: {
                                        HStack(spacing: 6) {
                                            Text(Format.time(c.start)).font(.caption.monospacedDigit()).foregroundStyle(Theme.accent)
                                            Text(c.title).font(.callout)
                                        }
                                        .padding(.horizontal, 10).padding(.vertical, 5)
                                        .background(Capsule().fill(.quaternary.opacity(0.6)))
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                    }
                    HStack(spacing: 10) {
                        if !a.highlights.isEmpty {
                            Button(action: onOpenClips) {
                                Label("Клипы для Shorts · \(a.highlights.count)", systemImage: "film.stack")
                            }
                            .buttonStyle(.borderedProminent).tint(Theme.accent)
                        }
                        Button {
                            Exporter.copy(chaptersText(a))
                        } label: { Label("Таймкоды для YouTube", systemImage: "list.number") }
                            .disabled(a.chapters.isEmpty)
                        Spacer()
                        Button("Обновить") { library.analyze(t.id) }
                            .buttonStyle(.borderless)
                            .disabled(!ai.isReady)
                    }
                }
            }
            .padding(16)
            .background(card)
        } else if t.status == .done {
            if ai.isReady {
                HStack(spacing: 12) {
                    Image(systemName: "sparkles").font(.title2).foregroundStyle(Theme.gradient)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Разобрать запись с ИИ").font(.headline)
                        Text(t.analysisError ?? "Сводка, главы, задачи, поиск рекламы и моменты для клипов")
                            .font(.callout).foregroundStyle(t.analysisError == nil ? AnyShapeStyle(.secondary) : AnyShapeStyle(.orange))
                    }
                    Spacer()
                    Button("Разобрать") { library.analyze(t.id) }
                        .buttonStyle(.borderedProminent).tint(Theme.accent)
                }
                .padding(16)
                .background(card)
            } else {
                AISetupCard(compact: true)
            }
        }
    }

    private var card: some View {
        RoundedRectangle(cornerRadius: 16, style: .continuous).fill(.background.secondary)
    }

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
            content()
        }
    }

    private func chaptersText(_ a: Analysis) -> String {
        var chapters = a.chapters
        if chapters.first.map({ $0.start > 1 }) ?? false { chapters.insert(Chapter(start: 0, title: "Начало"), at: 0) }
        return chapters.map { "\(Format.time($0.start, alwaysHours: (transcript.duration ?? 0) >= 3600)) \($0.title)" }.joined(separator: "\n")
    }
}

/// Banner shown when ad reads were found: offers to cut them, with a clear "not recommended" note.
struct AdsBanner: View {
    let transcript: Transcript
    @Environment(Library.self) private var library

    var body: some View {
        let ads = transcript.analysis?.ads ?? []
        let total = ads.reduce(0) { $0 + ($1.end - $1.start) }
        HStack(spacing: 12) {
            Image(systemName: "megaphone").foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text(transcript.adsCut
                     ? "Реклама вырезана из текста (\(ads.count), \(Format.duration(total)))"
                     : "Похоже на рекламу: \(ads.count) \(ads.count == 1 ? "вставка" : "вставки") · \(Format.duration(total))")
                    .font(.callout.weight(.medium))
                Text(transcript.adsCut
                     ? "Аудио не изменено. Вернуть можно в любой момент."
                     : "Отмечена серым курсивом. Вырезать не рекомендуется: ИИ может ошибиться и убрать часть разговора.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if transcript.adsCut {
                Button("Вернуть") { library.setAdsCut(transcript.id, false) }
            } else {
                Button("Вырезать из текста") { library.setAdsCut(transcript.id, true) }
                    .help("Не рекомендуется: ИИ может ошибиться")
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(.quaternary))
    }
}

/// Chat with the recording. Answers cite timestamps, which are clickable and jump the player.
struct ChatPanel: View {
    let id: UUID
    let player: PlayerController

    struct Message: Identifiable { let id = UUID(); let role: String; var text: String }

    @Environment(Library.self) private var library
    @State private var ai = AIEngine.shared
    @State private var messages: [Message] = []
    @State private var input = ""
    @State private var task: Task<Void, Never>?

    private let suggestions = ["О чём эта запись?", "Какие решения приняли?", "Самые спорные моменты", "Сделай пост для Telegram"]

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "sparkles").foregroundStyle(Theme.gradient)
                Text("Чат с записью").font(.headline)
                Spacer()
                if !messages.isEmpty {
                    Button { messages = []; task?.cancel(); task = nil } label: { Image(systemName: "square.and.pencil") }
                        .buttonStyle(.borderless).help("Новый чат")
                }
            }
            .padding(14)
            Divider()

            if !ai.isReady {
                AISetupCard(compact: true).padding(14)
                Spacer()
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 12) {
                            if messages.isEmpty {
                                Text("Спросите что угодно по записи — ответ будет со ссылками на моменты.")
                                    .font(.callout).foregroundStyle(.secondary)
                                ForEach(suggestions, id: \.self) { s in
                                    Button { send(s) } label: {
                                        Text(s).font(.callout)
                                            .padding(.horizontal, 10).padding(.vertical, 6)
                                            .background(Capsule().strokeBorder(Theme.accent.opacity(0.5)))
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                            ForEach(messages) { bubble($0).id($0.id) }
                        }
                        .padding(14)
                    }
                    .onChange(of: messages.last?.text) { _, _ in
                        if let last = messages.last { proxy.scrollTo(last.id, anchor: .bottom) }
                    }
                }
                Divider()
                HStack(spacing: 8) {
                    TextField("Спросите про запись…", text: $input, axis: .vertical)
                        .textFieldStyle(.plain)
                        .lineLimit(1...5)
                        .onSubmit { send(input) }
                    Button { task != nil ? stop() : send(input) } label: {
                        Image(systemName: task != nil ? "stop.circle.fill" : "arrow.up.circle.fill")
                            .font(.title2).foregroundStyle(Theme.accent)
                    }
                    .buttonStyle(.plain)
                    .disabled(task == nil && input.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                .padding(12)
            }
        }
        .environment(\.openURL, OpenURLAction { url in
            if url.scheme == "murmur-seek", let t = Double(url.host() ?? "") {
                player.seek(to: t, play: true)
                return .handled
            }
            return .systemAction
        })
    }

    private func bubble(_ m: Message) -> some View {
        HStack {
            if m.role == "user" { Spacer(minLength: 30) }
            Group {
                if m.role == "assistant", m.text.isEmpty {
                    ProgressView().controlSize(.small)
                } else {
                    Text(m.role == "assistant" ? linked(m.text) : AttributedString(m.text))
                        .textSelection(.enabled)
                        .lineSpacing(3)
                }
            }
            .padding(10)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(m.role == "user" ? AnyShapeStyle(Theme.accent.opacity(0.18)) : AnyShapeStyle(.background.secondary)))
            if m.role == "assistant" { Spacer(minLength: 30) }
        }
    }

    /// Markdown, with every [mm:ss] / [h:mm:ss] turned into a link that seeks the player.
    private func linked(_ text: String) -> AttributedString {
        let pattern = #"\[?(\d{1,2}):(\d{2})(?::(\d{2}))?\]?"#
        let regex = try? NSRegularExpression(pattern: pattern)
        let ns = text as NSString
        var out = ""
        var last = 0
        for m in regex?.matches(in: text, range: NSRange(location: 0, length: ns.length)) ?? [] {
            out += ns.substring(with: NSRange(location: last, length: m.range.location - last))
            let a = Int(ns.substring(with: m.range(at: 1))) ?? 0
            let b = Int(ns.substring(with: m.range(at: 2))) ?? 0
            let c = m.range(at: 3).location != NSNotFound ? Int(ns.substring(with: m.range(at: 3))) : nil
            let seconds = c.map { a * 3600 + b * 60 + $0 } ?? (a * 60 + b)
            let label = c.map { String(format: "%d:%02d:%02d", a, b, $0) } ?? String(format: "%d:%02d", a, b)
            out += "[▶ \(label)](murmur-seek://\(seconds))"
            last = m.range.location + m.range.length
        }
        out += ns.substring(from: last)
        return (try? AttributedString(markdown: out, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(text)
    }

    private func send(_ text: String) {
        let q = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty, task == nil, let t = library.transcript(id) else { return }
        input = ""
        messages.append(Message(role: "user", text: q))
        messages.append(Message(role: "assistant", text: ""))
        let context = Retrieval.context(for: q, in: TranscriptLines(t))
        var history: [AIEngine.Message] = [AIEngine.Message(role: "system", content: """
        Ты — помощник, который отвечает на вопросы по записи «\(t.title)». Отвечай по-русски, по делу, \
        опираясь только на фрагменты расшифровки ниже. Ссылайся на моменты в формате [мм:сс] — время берётся \
        из квадратных скобок строки. Если ответа во фрагментах нет — честно скажи. Можно использовать **жирный** и списки.

        \(t.analysis.map { "Краткая сводка записи: \($0.summary)\n\n" } ?? "")Фрагменты расшифровки:
        \(context)
        """)]
        for m in messages.dropLast() { history.append(AIEngine.Message(role: m.role, content: m.text)) }
        let model = ai.model
        task = Task {
            do {
                for try await piece in AIEngine.stream(model: model, messages: history) {
                    messages[messages.count - 1].text += piece
                }
                messages[messages.count - 1].text = AIEngine.stripThinking(messages[messages.count - 1].text)
            } catch is CancellationError {
            } catch {
                messages[messages.count - 1].text = "⚠️ \(error.localizedDescription)"
            }
            task = nil
        }
    }

    private func stop() {
        task?.cancel()
        task = nil
    }
}

/// Wrapping row layout for chips.
struct FlowLayout: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 600
        var x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0
        for s in subviews {
            let size = s.sizeThatFits(.unspecified)
            if x + size.width > width, x > 0 { x = 0; y += rowHeight + spacing; rowHeight = 0 }
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
        return CGSize(width: width, height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, rowHeight: CGFloat = 0
        for s in subviews {
            let size = s.sizeThatFits(.unspecified)
            if x + size.width > bounds.maxX, x > bounds.minX { x = bounds.minX; y += rowHeight + spacing; rowHeight = 0 }
            s.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}
