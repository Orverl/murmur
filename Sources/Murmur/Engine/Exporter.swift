import AppKit
import UniformTypeIdentifiers

enum ExportFormat: String, CaseIterable, Identifiable {
    case txt, txtTimed, dialog, srt, srtTranslated, vtt, md, json

    var id: String { rawValue }
    var fileExtension: String {
        switch self {
        case .txtTimed, .dialog: "txt"
        case .srtTranslated: "srt"
        default: rawValue
        }
    }

    var title: String {
        switch self {
        case .txt: "Текст (.txt)"
        case .txtTimed: "Текст с таймкодами (.txt)"
        case .dialog: "Диалог по спикерам (.txt)"
        case .srt: "Субтитры SRT (.srt)"
        case .srtTranslated: "Субтитры перевода (.srt)"
        case .vtt: "Субтитры WebVTT (.vtt)"
        case .md: "Markdown с таймкодами (.md)"
        case .json: "JSON (.json)"
        }
    }

    var icon: String {
        switch self {
        case .txt, .txtTimed: "doc.plaintext"
        case .dialog: "person.2"
        case .srt, .vtt, .srtTranslated: "captions.bubble"
        case .md: "text.document"
        case .json: "curlybraces"
        }
    }
}

enum Exporter {
    static func render(_ t: Transcript, as format: ExportFormat) -> String {
        var t = t
        t.segments = t.visibleSegments
        switch format {
        case .txt:
            return t.segments.map(\.text).joined(separator: "\n")
        case .txtTimed:
            return t.segments.map { "[\(Format.time($0.start))] \($0.text)" }.joined(separator: "\n")
        case .dialog:
            return t.dialogText
        case .srt:
            return t.segments.enumerated().map { i, s in
                "\(i + 1)\n\(stamp(s.start, ",")) --> \(stamp(s.end, ","))\n\(prefix(t, s))\(s.text)\n"
            }.joined(separator: "\n")
        case .srtTranslated:
            return t.segments.enumerated().map { i, s in
                "\(i + 1)\n\(stamp(s.start, ",")) --> \(stamp(s.end, ","))\n\(s.translation ?? s.text)\n"
            }.joined(separator: "\n")
        case .vtt:
            return "WEBVTT\n\n" + t.segments.map { s in
                let text = t.hasSpeakers ? s.speaker.map { "<v \(t.speakerName($0))>\(s.text)" } ?? s.text : s.text
                return "\(stamp(s.start, ".")) --> \(stamp(s.end, "."))\n\(text)\n"
            }.joined(separator: "\n")
        case .md:
            var out = "# \(t.title)\n\n"
            if let a = t.analysis {
                out += "## Сводка\n\n\(a.summary)\n\n"
                if !a.keyPoints.isEmpty { out += "## Главное\n\n" + a.keyPoints.map { "- \($0)" }.joined(separator: "\n") + "\n\n" }
                if !a.actionItems.isEmpty { out += "## Задачи\n\n" + a.actionItems.map { "- [ ] \($0)" }.joined(separator: "\n") + "\n\n" }
                if !a.chapters.isEmpty { out += "## Главы\n\n" + a.chapters.map { "- \(Format.time($0.start)) \($0.title)" }.joined(separator: "\n") + "\n\n" }
                out += "## Расшифровка\n\n"
            } else if let summary = t.summary, !summary.isEmpty { out += "## Сводка\n\n\(summary)\n\n## Расшифровка\n\n" }
            out += t.turns.map { turn in
                let body = turn.segments.map { "**[\(Format.time($0.start))]** \($0.text)" }.joined(separator: "\n\n")
                return turn.speaker.map { t.hasSpeakers ? "### \(t.speakerName($0))\n\n\(body)" : body } ?? body
            }.joined(separator: "\n\n")
            return out + "\n"
        case .json:
            let payload: [String: Any] = [
                "title": t.title,
                "language": t.detectedLanguage ?? "",
                "duration": t.duration ?? 0,
                "segments": t.segments.map { s -> [String: Any] in
                    var item: [String: Any] = ["start": s.start, "end": s.end, "text": s.text]
                    if t.hasSpeakers, let sp = s.speaker { item["speaker"] = t.speakerName(sp) }
                    if let words = s.words { item["words"] = words.map { ["word": $0.text.trimmingCharacters(in: .whitespaces), "start": $0.start, "end": $0.end] } }
                    return item
                },
            ]
            let data = (try? JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted, .withoutEscapingSlashes])) ?? Data()
            return String(decoding: data, as: UTF8.self)
        }
    }

    @MainActor
    static func save(_ t: Transcript, as format: ExportFormat) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "\(t.title).\(format.fileExtension)"
        panel.allowedContentTypes = [UTType(filenameExtension: format.fileExtension) ?? .plainText]
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        try? render(t, as: format).write(to: url, atomically: true, encoding: .utf8)
    }

    static func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    private static func prefix(_ t: Transcript, _ s: Segment) -> String {
        guard t.hasSpeakers, let sp = s.speaker else { return "" }
        return "[\(t.speakerName(sp))] "
    }

    private static func stamp(_ seconds: Double, _ sep: String) -> String {
        let ms = Int((seconds * 1000).rounded())
        return String(format: "%02d:%02d:%02d%@%03d", ms / 3_600_000, (ms / 60_000) % 60, (ms / 1000) % 60, sep, ms % 1000)
    }
}
