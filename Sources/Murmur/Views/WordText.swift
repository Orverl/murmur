import AppKit
import SwiftUI

/// Text plus the character range and timing of every word in it.
struct TimedText: Equatable {
    struct Run: Equatable {
        let range: NSRange
        let start: Double
        let end: Double
    }

    var string = ""
    var runs: [Run] = []
    var adRanges: [NSRange] = []

    init(segments: [Segment], isAd: (Segment) -> Bool = { _ in false }) {
        for seg in segments {
            let segStart = (string as NSString).length
            let words = seg.words ?? [Word(text: seg.text, start: seg.start, end: seg.end)]
            for (i, w) in words.enumerated() {
                var piece = w.text
                if string.isEmpty {
                    piece = String(piece.drop { $0.isWhitespace })
                } else if i == 0, !piece.hasPrefix(" ") {
                    piece = " " + piece
                }
                let lead = piece.prefix { $0.isWhitespace }.utf16.count
                let location = (string as NSString).length
                string += piece
                runs.append(Run(range: NSRange(location: location + lead, length: piece.utf16.count - lead),
                                start: w.start, end: w.end))
            }
            if isAd(seg) {
                adRanges.append(NSRange(location: segStart, length: (string as NSString).length - segStart))
            }
        }
    }

    func activeRun(at time: Double) -> Int? {
        // Runs are in time order: binary search for the last word that has started.
        var lo = 0, hi = runs.count - 1, found: Int?
        while lo <= hi {
            let mid = (lo + hi) / 2
            if runs[mid].start <= time + 0.03 { found = mid; lo = mid + 1 } else { hi = mid - 1 }
        }
        return found
    }
}

/// Selectable transcript text with search hits and (optionally) the currently spoken word highlighted.
struct WordText: View, Equatable {
    let text: TimedText
    var activeRun: Int?
    let query: String
    let fontSize: CGFloat

    var body: some View {
        Text(attributed)
            .font(.system(size: fontSize))
            .lineSpacing(fontSize * 0.3)
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var attributed: AttributedString {
        var a = AttributedString(text.string)
        for r in text.adRanges {
            // Suspected ad reads: grey italic, still fully readable and copyable.
            if let range = Range(r, in: a) {
                a[range].font = .system(size: fontSize).italic()
                a[range].foregroundColor = .secondary
            }
        }
        if !query.isEmpty {
            let ns = text.string as NSString
            var search = NSRange(location: 0, length: ns.length)
            while true {
                let r = ns.range(of: query, options: [.caseInsensitive, .diacriticInsensitive], range: search)
                guard r.location != NSNotFound else { break }
                if let range = Range(r, in: a) { a[range].backgroundColor = Theme.accent.opacity(0.32) }
                search = NSRange(location: r.upperBound, length: ns.length - r.upperBound)
            }
        }
        if let i = activeRun, text.runs.indices.contains(i) {
            let current = text.runs[i].range
            let total = (text.string as NSString).length
            if current.upperBound < total, let rest = Range(NSRange(location: current.upperBound, length: total - current.upperBound), in: a) {
                a[rest].foregroundColor = .secondary
            }
            if let range = Range(current, in: a) {
                a[range].foregroundColor = Theme.accent
                a[range].backgroundColor = Theme.accent.opacity(0.16)
            }
        }
        return a
    }
}

/// The one block that is playing right now: the only view that re-renders on every player tick.
struct LiveWordText: View {
    let text: TimedText
    let player: PlayerController
    let query: String
    let fontSize: CGFloat

    var body: some View {
        // .equatable(): the text is only rebuilt when the highlighted word actually changes.
        WordText(text: text, activeRun: text.activeRun(at: player.currentTime), query: query, fontSize: fontSize)
            .equatable()
    }
}

/// Keeps copied transcript text plain: whatever this app puts on the pasteboard is reduced to a bare string,
/// so highlights, colours and fonts never travel with a copy.
@MainActor
final class PlainPasteboard {
    static let shared = PlainPasteboard()
    private var lastChange = NSPasteboard.general.changeCount
    private var timer: Timer?

    func start() {
        timer = Timer.scheduledTimer(withTimeInterval: 0.4, repeats: true) { _ in
            MainActor.assumeIsolated { PlainPasteboard.shared.check() }
        }
    }

    private func check() {
        let pb = NSPasteboard.general
        guard pb.changeCount != lastChange else { return }
        lastChange = pb.changeCount
        guard NSApp.isActive, let types = pb.types, types.contains(.string),
              types.contains(where: { $0 != .string && $0.rawValue != "public.utf8-plain-text" }),
              let string = pb.string(forType: .string) else { return }
        pb.clearContents()
        pb.setString(string, forType: .string)
        lastChange = pb.changeCount
    }
}
