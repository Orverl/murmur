import SwiftUI

enum Theme {
    /// One brand colour (user-selectable) on a neutral base. `gradient` is a near-solid accent,
    /// kept so existing call sites stay valid.
    static var accent: Color { AccentChoice.current.color }
    static var accent2: Color { AccentChoice.current.color.opacity(0.85) }
    static var gradient: LinearGradient { LinearGradient(colors: [accent2, accent], startPoint: .top, endPoint: .bottom) }

    enum Radius {
        static let small: CGFloat = 8
        static let card: CGFloat = 12
        static let large: CGFloat = 16
    }

    enum Space {
        static let xs: CGFloat = 4
        static let s: CGFloat = 8
        static let m: CGFloat = 12
        static let l: CGFloat = 16
        static let xl: CGFloat = 24
        static let page: CGFloat = 32
    }

    static func kindColor(_ kind: Transcript.Kind) -> Color {
        switch kind {
        case .call: Color(red: 0.95, green: 0.33, blue: 0.33)
        case .video: Color(red: 0.20, green: 0.56, blue: 0.98)
        case .audio: accent
        }
    }

    private static let speakerPalette: [Color] = [
        Color(red: 0.55, green: 0.42, blue: 1.0), Color(red: 0.15, green: 0.68, blue: 0.95),
        Color(red: 0.98, green: 0.55, blue: 0.20), Color(red: 0.20, green: 0.78, blue: 0.55),
        Color(red: 0.95, green: 0.35, blue: 0.60), Color(red: 0.85, green: 0.72, blue: 0.15),
        Color(red: 0.35, green: 0.55, blue: 1.0), Color(red: 0.90, green: 0.30, blue: 0.30),
    ]

    static func speakerColor(_ index: Int) -> Color { speakerPalette[index % speakerPalette.count] }
}

enum AccentChoice: String, CaseIterable, Identifiable {
    case violet, blue, teal, green, orange, pink, graphite
    var id: String { rawValue }

    static var current: AccentChoice {
        AccentChoice(rawValue: UserDefaults.standard.string(forKey: Keys.accent) ?? "") ?? .violet
    }

    var color: Color {
        switch self {
        case .violet: Color(red: 0.40, green: 0.37, blue: 0.96)
        case .blue: Color(red: 0.16, green: 0.50, blue: 0.98)
        case .teal: Color(red: 0.05, green: 0.62, blue: 0.66)
        case .green: Color(red: 0.20, green: 0.66, blue: 0.33)
        case .orange: Color(red: 0.96, green: 0.52, blue: 0.12)
        case .pink: Color(red: 0.93, green: 0.30, blue: 0.56)
        case .graphite: Color(red: 0.42, green: 0.44, blue: 0.48)
        }
    }

    var title: String {
        switch self {
        case .violet: "Фиолетовый"
        case .blue: "Синий"
        case .teal: "Бирюзовый"
        case .green: "Зелёный"
        case .orange: "Оранжевый"
        case .pink: "Розовый"
        case .graphite: "Графит"
        }
    }
}

enum AppearanceChoice: String, CaseIterable, Identifiable {
    case system, light, dark
    var id: String { rawValue }
    var title: String {
        switch self {
        case .system: "Как в системе"
        case .light: "Светлая"
        case .dark: "Тёмная"
        }
    }

    static var current: AppearanceChoice {
        AppearanceChoice(rawValue: UserDefaults.standard.string(forKey: Keys.appearance) ?? "") ?? .system
    }

    /// Applies to every window of the app, including Settings and sheets.
    @MainActor static func apply() {
        switch current {
        case .system: NSApp.appearance = nil
        case .light: NSApp.appearance = NSAppearance(named: .aqua)
        case .dark: NSApp.appearance = NSAppearance(named: .darkAqua)
        }
    }
}

/// Small rounded label used for metadata ("12 мин", "Русский", …).
struct Chip: View {
    let icon: String
    let text: String
    var tint: Color = .secondary

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: icon).imageScale(.small)
            Text(text)
        }
        .font(.callout)
        .foregroundStyle(tint)
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(Capsule().fill(.quaternary.opacity(0.6)))
    }
}

struct ProgressRing: View {
    let progress: Double
    var lineWidth: CGFloat = 2.5

    var body: some View {
        ZStack {
            Circle().stroke(.quaternary, lineWidth: lineWidth)
            Circle()
                .trim(from: 0, to: max(0.03, progress))
                .stroke(Theme.gradient, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .animation(.easeOut(duration: 0.3), value: progress)
        }
    }
}

/// Tinted tile showing what kind of recording this is.
struct KindTile: View {
    let kind: Transcript.Kind
    var size: CGFloat = 30

    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
            .fill(Theme.kindColor(kind).opacity(0.16))
            .frame(width: size, height: size)
            .overlay {
                Image(systemName: kind.icon)
                    .font(.system(size: size * 0.44, weight: .semibold))
                    .foregroundStyle(Theme.kindColor(kind))
            }
    }
}

/// Card surface used across the app.
struct CardBackground: ViewModifier {
    var padding: CGFloat = Theme.Space.l
    func body(content: Content) -> some View {
        content
            .padding(padding)
            .background(RoundedRectangle(cornerRadius: Theme.Radius.large, style: .continuous).fill(.background.secondary))
            .overlay(RoundedRectangle(cornerRadius: Theme.Radius.large, style: .continuous).strokeBorder(.primary.opacity(0.06)))
    }
}

extension View {
    func card(padding: CGFloat = Theme.Space.l) -> some View { modifier(CardBackground(padding: padding)) }
}

/// Small uppercase section title.
struct SectionTitle: View {
    let text: String
    var icon: String?
    var body: some View {
        HStack(spacing: 6) {
            if let icon { Image(systemName: icon) }
            Text(text.uppercased()).tracking(0.6)
        }
        .font(.caption.weight(.semibold))
        .foregroundStyle(.secondary)
    }
}

/// Five dots used to rate model speed and quality.
struct Meter: View {
    let value: Int
    let tint: Color

    var body: some View {
        HStack(spacing: 3) {
            ForEach(1...5, id: \.self) { i in
                Capsule()
                    .fill(i <= value ? AnyShapeStyle(tint) : AnyShapeStyle(.quaternary))
                    .frame(width: 10, height: 4)
            }
        }
    }
}
