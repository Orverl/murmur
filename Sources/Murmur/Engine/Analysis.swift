import Foundation

/// A transcript flattened into numbered lines ("L12 [3:41] Андрей: …"), which is what the model reads.
/// Lines are short merged runs of segments, so the model can point at moments by line number.
struct TranscriptLines {
    struct Line {
        let index: Int
        let start: Double
        let end: Double
        let text: String
        let rendered: String
    }

    let lines: [Line]

    init(_ t: Transcript, maxSeconds: Double = 20) {
        var out: [Line] = []
        var group: [Segment] = []
        func flush() {
            guard let first = group.first, let last = group.last else { return }
            let text = group.map(\.text).joined(separator: " ")
            let who = t.hasSpeakers ? first.speaker.map { "\(t.speakerName($0)): " } ?? "" : ""
            out.append(Line(index: out.count, start: first.start, end: last.end, text: text,
                            rendered: "L\(out.count) [\(Format.time(first.start))] \(who)\(text)"))
            group = []
        }
        for s in t.segments {
            if let first = group.first, s.end - first.start > maxSeconds || (t.hasSpeakers && s.speaker != first.speaker) {
                flush()
            }
            group.append(s)
        }
        flush()
        lines = out
    }

    /// Consecutive slices of at most `maxChars` characters, so each request fits the model's context.
    func chunks(maxChars: Int = 11_000) -> [[Line]] {
        var result: [[Line]] = []
        var current: [Line] = []
        var size = 0
        for l in lines {
            if size + l.rendered.count > maxChars, !current.isEmpty {
                result.append(current)
                current = []
                size = 0
            }
            current.append(l)
            size += l.rendered.count + 1
        }
        if !current.isEmpty { result.append(current) }
        return result
    }

    func line(_ i: Int) -> Line? { lines.indices.contains(i) ? lines[i] : nil }
}

enum Analyzer {
    private struct ChunkResult: Decodable {
        struct ChapterOut: Decodable { let line: Int; let title: String }
        struct AdOut: Decodable { let from: Int; let to: Int; let reason: String }
        struct HighlightOut: Decodable { let from: Int; let to: Int; let title: String; let hook: String; let score: Int }
        let summary: String
        let chapters: [ChapterOut]
        let ads: [AdOut]
        let highlights: [HighlightOut]
        let keyPoints: [String]?
        let actionItems: [String]?
    }

    private struct FinalResult: Decodable {
        let summary: String
        let keyPoints: [String]
        let actionItems: [String]
    }

    private static let system = """
    Ты — редактор, который разбирает расшифровки разговоров, интервью, подкастов и встреч. \
    Пиши по-русски, коротко и по делу. Строки расшифровки пронумерованы: L<номер> [время] текст. \
    Номера строк используй только в полях line/from/to — в текстах (summary, title, hook, пункты) не упоминай \
    ни номера строк, ни время. Если запись не на русском, пересказывай её по-русски точно: не искажай слова \
    и названия (elephants — слоны, а не что-то похожее по звучанию). Отвечай строго в формате JSON по заданной схеме.
    """

    private static let chunkSchema: [String: Any] = [
        "type": "object",
        "properties": [
            "summary": ["type": "string"],
            "chapters": ["type": "array", "items": ["type": "object",
                "properties": ["line": ["type": "integer"], "title": ["type": "string"]], "required": ["line", "title"]]],
            "ads": ["type": "array", "items": ["type": "object",
                "properties": ["from": ["type": "integer"], "to": ["type": "integer"], "reason": ["type": "string"]],
                "required": ["from", "to", "reason"]]],
            "highlights": ["type": "array", "items": ["type": "object",
                "properties": ["from": ["type": "integer"], "to": ["type": "integer"], "title": ["type": "string"],
                               "hook": ["type": "string"], "score": ["type": "integer"]],
                "required": ["from", "to", "title", "hook", "score"]]],
        ],
        "required": ["summary", "chapters", "ads", "highlights"],
    ]

    private static var singleSchema: [String: Any] {
        var s = chunkSchema
        var props = s["properties"] as! [String: Any]
        props["keyPoints"] = ["type": "array", "items": ["type": "string"]]
        props["actionItems"] = ["type": "array", "items": ["type": "string"]]
        s["properties"] = props
        s["required"] = ["summary", "keyPoints", "actionItems", "chapters", "ads", "highlights"]
        return s
    }

    private static let finalSchema: [String: Any] = [
        "type": "object",
        "properties": [
            "summary": ["type": "string"],
            "keyPoints": ["type": "array", "items": ["type": "string"]],
            "actionItems": ["type": "array", "items": ["type": "string"]],
        ],
        "required": ["summary", "keyPoints", "actionItems"],
    ]

    /// Summary, chapters, ad reads and clip-worthy moments in one pass over the transcript (map), then a final summary (reduce).
    static func analyze(_ t: Transcript, model: String, progress: @escaping @Sendable (Double) -> Void) async throws -> Analysis {
        let lines = TranscriptLines(t)
        let chunks = lines.chunks()
        var analysis = Analysis()
        var partSummaries: [String] = []

        let single = chunks.count == 1
        for (n, chunk) in chunks.enumerated() {
            try Task.checkCancellation()
            let prompt = """
            \(single ? "Вся запись" : "Фрагмент \(n + 1) из \(chunks.count)"):

            \(chunk.map(\.rendered).joined(separator: "\n"))

            Задачи:
            1. summary — 2–4 предложения: о чём этот фрагмент.
            2. chapters — где начинаются новые темы (не чаще раза в 3–5 минут). title — 2–6 слов.
            3. ads — ТОЛЬКО рекламные вставки и спонсорские интеграции (реклама бренда, промокоды, «подписывайтесь»). \
            Обычное обсуждение компаний рекламой не считается. Если рекламы нет — пустой массив.
            4. highlights — 0–3 самых сильных самодостаточных момента для коротких вертикальных видео (20–60 секунд): \
            неожиданная мысль, сильная эмоция, спор, полезный совет, смешной момент. title — о чём момент, \
            hook — цепляющий заголовок для видео до 7 слов, score — насколько это зайдёт в соцсетях, от 1 до 10.\(single ? """

            5. keyPoints — 3–8 главных мыслей. actionItems — договорённости и задачи (кто, что, когда), если звучали; иначе пустой массив.
            """ : "")
            """
            let r = try await AIEngine.json(ChunkResult.self, model: model, system: system, user: prompt,
                                            schema: single ? singleSchema : chunkSchema)
            partSummaries.append(r.summary)
            if single {
                analysis.summary = clean(r.summary)
                analysis.keyPoints = (r.keyPoints ?? []).map(clean)
                analysis.actionItems = (r.actionItems ?? []).map(clean)
            }
            for c in r.chapters {
                if let l = lines.line(c.line) { analysis.chapters.append(Chapter(start: l.start, title: c.title)) }
            }
            for a in r.ads {
                if let from = lines.line(min(a.from, a.to)), let to = lines.line(max(a.from, a.to)), to.end - from.start < 300 {
                    analysis.ads.append(AdRange(start: from.start, end: to.end, reason: a.reason, source: "ai"))
                }
            }
            for h in r.highlights {
                guard let from = lines.line(min(h.from, h.to)), let to = lines.line(max(h.from, h.to)) else { continue }
                let start = from.start
                var end = to.end
                if end - start < 15 { end = min(start + 30, t.duration ?? end + 30) }
                if end - start > 75 { end = start + 60 }
                analysis.highlights.append(Highlight(start: start, end: end, title: h.title, hook: h.hook,
                                                     score: max(1, min(10, h.score))))
            }
            progress(Double(n + 1) / Double(chunks.count + 1))
        }

        if !single {
        let final = try await AIEngine.json(FinalResult.self, model: model, system: system, user: """
        Вот краткие пересказы частей одной записи по порядку:

        \(partSummaries.enumerated().map { "Часть \($0.offset + 1): \($0.element)" }.joined(separator: "\n"))

        summary — общая сводка всей записи в 3–5 предложениях. keyPoints — 4–8 главных мыслей. \
        actionItems — договорённости и задачи (кто, что, когда), если они звучали; иначе пустой массив.
        """, schema: finalSchema)
        analysis.summary = clean(final.summary)
        analysis.keyPoints = final.keyPoints.map(clean)
        analysis.actionItems = final.actionItems.map(clean)
        }

        analysis.chapters = dedupeChapters(analysis.chapters)
        analysis.highlights = analysis.highlights.sorted { $0.score > $1.score }.prefix(10).map { $0 }
        if let videoID = youtubeID(in: t.sourcePath), let sponsor = await SponsorBlock.segments(videoID) {
            // Crowd-sourced timings are more precise than the model's guess for YouTube videos.
            analysis.ads = sponsor + analysis.ads.filter { ai in !sponsor.contains { $0.start < ai.end && ai.start < $0.end } }
        }
        analysis.ads.sort { $0.start < $1.start }
        progress(1)
        return analysis
    }

    /// Drops line references the model sometimes leaks into prose, e.g. "(L12 [04:32])".
    private static func clean(_ s: String) -> String {
        s.replacingOccurrences(of: #"\s*\(?\bL\d+\b(\s*\[[\d:]+\])?\)?"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"\s*\[\d{1,2}:\d{2}(:\d{2})?\]"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"[,;]?\s*\(?\b\d{1,2}:\d{2}(:\d{2})?\)?\s*$"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
    }

    private static func dedupeChapters(_ chapters: [Chapter]) -> [Chapter] {
        var out: [Chapter] = []
        for c in chapters.sorted(by: { $0.start < $1.start }) where out.last.map({ c.start - $0.start > 90 }) ?? true {
            out.append(c)
        }
        return out
    }

    static func youtubeID(in path: String) -> String? {
        guard let r = path.range(of: #"\[([A-Za-z0-9_-]{11})\]"#, options: .regularExpression) else { return nil }
        return String(path[r].dropFirst().dropLast())
    }
}

enum SponsorBlock {
    /// Community-marked sponsor reads for a YouTube video (sponsor.ajay.app). Only the video id is sent.
    static func segments(_ videoID: String) async -> [AdRange]? {
        var c = URLComponents(string: "https://sponsor.ajay.app/api/skipSegments")!
        c.queryItems = [URLQueryItem(name: "videoID", value: videoID),
                        URLQueryItem(name: "categories", value: #"["sponsor","selfpromo","interaction"]"#)]
        guard let url = c.url, let (data, response) = try? await URLSession.shared.data(from: url),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        struct S: Decodable { let segment: [Double]; let category: String }
        guard let items = try? JSONDecoder().decode([S].self, from: data) else { return nil }
        let names = ["sponsor": "Спонсорская интеграция", "selfpromo": "Самореклама", "interaction": "Призыв подписаться"]
        return items.compactMap { s in
            guard s.segment.count == 2 else { return nil }
            return AdRange(start: s.segment[0], end: s.segment[1], reason: names[s.category] ?? "Реклама", source: "sponsorblock")
        }
    }
}

enum Translator {
    private struct Out: Decodable { struct Item: Decodable { let i: Int; let t: String }; let lines: [Item] }

    private static let schema: [String: Any] = [
        "type": "object",
        "properties": ["lines": ["type": "array", "items": ["type": "object",
            "properties": ["i": ["type": "integer"], "t": ["type": "string"]], "required": ["i", "t"]]]],
        "required": ["lines"],
    ]

    static let languages = ["Русский", "English", "Українська", "Deutsch", "Français", "Español", "Italiano",
                            "Português", "Polski", "Türkçe", "中文", "日本語", "한국어", "العربية"]

    /// Translates segment by segment in batches, keeping the original timing, so translated subtitles line up.
    static func translate(_ segments: [Segment], to language: String, model: String,
                          onBatch: @escaping @Sendable ([UUID: String], Double) -> Void) async throws {
        let batchSize = 50
        let batches = stride(from: 0, to: segments.count, by: batchSize).map { Array(segments[$0..<min($0 + batchSize, segments.count)]) }
        for (n, batch) in batches.enumerated() {
            try Task.checkCancellation()
            let numbered = batch.enumerated().map { "\($0.offset): \($0.element.text)" }.joined(separator: "\n")
            let out = try await AIEngine.json(Out.self, model: model, system: """
            Ты — профессиональный переводчик субтитров. Переводи естественно, сохраняя смысл и тон разговорной речи. \
            Каждую строку переводи отдельно, не объединяй и не пропускай строки. Имена собственные транслитерируй.
            """, user: "Переведи на язык: \(language). Верни все строки с теми же номерами.\n\n\(numbered)", schema: schema)
            var result: [UUID: String] = [:]
            for item in out.lines where batch.indices.contains(item.i) {
                result[batch[item.i].id] = item.t
            }
            onBatch(result, Double(n + 1) / Double(batches.count))
        }
    }
}

enum Retrieval {
    /// Picks the lines most relevant to a question (word overlap with crude stemming), plus neighbours for context.
    static func context(for question: String, in lines: TranscriptLines, maxChars: Int = 10_000) -> String {
        func stems(_ s: String) -> Set<String> {
            Set(s.lowercased().components(separatedBy: CharacterSet.letters.inverted)
                .filter { $0.count >= 4 }.map { String($0.prefix(5)) })
        }
        let all = lines.lines
        guard all.reduce(0, { $0 + $1.rendered.count }) > maxChars else {
            return all.map(\.rendered).joined(separator: "\n")
        }
        let q = stems(question)
        let scored = all.map { l in (l.index, q.intersection(stems(l.text)).count) }
            .filter { $0.1 > 0 }
            .sorted { $0.1 > $1.1 }
        var picked = Set<Int>()
        var size = 0
        for (i, _) in scored {
            for j in max(0, i - 1)...min(all.count - 1, i + 1) where !picked.contains(j) {
                picked.insert(j)
                size += all[j].rendered.count
            }
            if size > maxChars { break }
        }
        if picked.isEmpty {
            // Nothing matched: give the model an even sample of the whole recording.
            let step = max(1, all.count / max(1, maxChars / 300))
            picked = Set(stride(from: 0, to: all.count, by: step))
        }
        return picked.sorted().map { all[$0].rendered }.joined(separator: "\n")
    }
}
