import AppKit
import LucarneCore
import Observation
import SwiftUI

/// Apparence choisie dans les réglages. Les vues qui lisent `Theme` se redessinent à chaque changement.
@Observable final class Appearance {
    static let shared = Appearance()

    enum Mode: String, CaseIterable, Identifiable {
        case night, black, graphite, light, auto
        var id: String { rawValue }
        var title: String { switch self { case .night: "Nuit"; case .black: "Noir"; case .graphite: "Graphite"; case .light: "Clair"; case .auto: "Automatique" } }
    }
    enum Accent: String, CaseIterable, Identifiable {
        case cyan, blue, violet, pink, green, neutral
        var id: String { rawValue }
        var title: String { switch self { case .cyan: "Cyan"; case .blue: "Bleu"; case .violet: "Violet"; case .pink: "Rose"; case .green: "Vert"; case .neutral: "Neutre" } }
        /// Une teinte claire sur fond sombre, une teinte foncée sur fond clair : lisible dans les deux cas.
        func color(light: Bool) -> Color {
            switch self {
            case .cyan: Color(hex: light ? 0x0069B4 : 0x56C8FF)
            case .blue: Color(hex: light ? 0x1C58C9 : 0x7DB1FF)
            case .violet: Color(hex: light ? 0x6540D0 : 0xB9A2FF)
            case .pink: Color(hex: light ? 0xAD2267 : 0xFF95C4)
            case .green: Color(hex: light ? 0x0A6B3D : 0x63E2A0)
            case .neutral: Color(hex: light ? 0x37414E : 0xD5DCE6)
            }
        }
    }
    enum TextSize: String, CaseIterable, Identifiable {
        case small, normal, large
        var id: String { rawValue }
        var title: String { switch self { case .small: "Petit"; case .normal: "Normal"; case .large: "Grand" } }
        var scale: CGFloat { switch self { case .small: 0.93; case .normal: 1; case .large: 1.12 } }
    }
    enum WindowSize: String, CaseIterable, Identifiable {
        case compact, normal, large
        var id: String { rawValue }
        var title: String { switch self { case .compact: "Compacte"; case .normal: "Normale"; case .large: "Grande" } }
        var size: CGSize { switch self { case .compact: CGSize(width: 700, height: 440); case .normal: CGSize(width: 780, height: 500); case .large: CGSize(width: 920, height: 620) } }
    }

    var mode: Mode { didSet { save("theme", mode.rawValue) } }
    var accent: Accent { didSet { save("accent", accent.rawValue) } }
    var text: TextSize { didSet { save("textSize", text.rawValue) } }
    var window: WindowSize { didSet { save("windowSize", window.rawValue) } }
    var translucent: Bool { didSet { save("translucent", translucent) } }
    private var systemLight: Bool
    var isLight: Bool { mode == .light || (mode == .auto && systemLight) }

    @ObservationIgnored var changed: () -> Void = {}
    @ObservationIgnored private var watch: NSKeyValueObservation?

    private init() {
        let d = UserDefaults.standard
        mode = d.string(forKey: "theme").flatMap(Mode.init) ?? .night
        accent = d.string(forKey: "accent").flatMap(Accent.init) ?? .cyan
        text = d.string(forKey: "textSize").flatMap(TextSize.init) ?? .normal
        window = d.string(forKey: "windowSize").flatMap(WindowSize.init) ?? .normal
        translucent = d.object(forKey: "translucent") == nil || d.bool(forKey: "translucent")
        systemLight = Self.lightNow
        watch = NSApp.observe(\.effectiveAppearance) { [weak self] _, _ in
            DispatchQueue.main.async { self?.systemLight = Self.lightNow; self?.changed() }
        }
    }
    private static var lightNow: Bool { NSApp.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) != .darkAqua }
    private func save(_ key: String, _ v: Any) { UserDefaults.standard.set(v, forKey: key); changed() }
}

/// Toutes les couleurs de l'app.
enum Theme {
    private static var a: Appearance { .shared }
    static var background: Color {
        switch a.mode {
        case _ where a.isLight: Color(hex: 0xF7F9FC)
        case .black: Color(hex: 0x000000)
        case .graphite: Color(hex: 0x1B1B1D)
        default: Color(hex: 0x0B0F17)
        }
    }
    static var raised: Color {
        switch a.mode {
        case _ where a.isLight: .white
        case .black: Color(hex: 0x131313)
        case .graphite: Color(hex: 0x29292C)
        default: Color(hex: 0x172030)
        }
    }
    /// Haut de la fenêtre, légèrement plus clair : la lumière vient d'en haut, comme sur l'icône.
    static var sky: Color {
        switch a.mode {
        case _ where a.isLight: .white
        case .black: Color(hex: 0x0B0B0C)
        case .graphite: Color(hex: 0x262629)
        default: Color(hex: 0x19212F)
        }
    }
    static var added: Color { Color(hex: a.isLight ? 0x0B6B3A : 0x6FE3A5) }
    static var removed: Color { Color(hex: a.isLight ? 0xB3261E : 0xFF9A93) }
    static var syntax: (comment: Color, string: Color, number: Color, keyword: Color) {
        a.isLight ? (Color(hex: 0x5F6B7A), Color(hex: 0x0B6B3A), Color(hex: 0x9A4600), Color(hex: 0x7A2FB8))
                  : (Color(hex: 0x8D99AA), Color(hex: 0x86DDA9), Color(hex: 0xFFC078), Color(hex: 0xC9A7FF))
    }
    static var heading: Font { .app(size: 12, weight: .semibold) }
    static var accent: Color { a.accent.color(light: a.isLight) }
    static var onAccent: Color { a.isLight ? .white : Color(hex: 0x07161C) }
    static var warning: Color { Color(hex: a.isLight ? 0x8A5200 : 0xFFBE5C) }     // réservé aux accords et aux erreurs
    static var text: Color { Color(hex: a.isLight ? 0x14181E : 0xE9EEF5) }
    static var muted: Color { Color(hex: a.isLight ? 0x4D5866 : 0x9BA8BA) }
    static var line: Color { (a.isLight ? Color.black : .white).opacity(a.isLight ? 0.11 : 0.09) }
    static var fill: Color { (a.isLight ? Color.black : .white).opacity(a.isLight ? 0.055 : 0.07) }
    static var border: Color { (a.isLight ? Color.black : .white).opacity(0.13) }

    static func mono(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font { .app(size: size, weight: weight, design: .monospaced) }
}

extension Font {
    /// Taille multipliée par le réglage « Taille du texte ».
    static func app(size: CGFloat, weight: Font.Weight = .regular, design: Font.Design = .default) -> Font {
        .system(size: size * Appearance.shared.text.scale, weight: weight, design: design)
    }
}

extension Color {
    init(hex: Int) { self.init(.sRGB, red: Double(hex >> 16 & 255) / 255, green: Double(hex >> 8 & 255) / 255, blue: Double(hex & 255) / 255) }
}

struct ActionButton: ButtonStyle {
    var primary = false
    func makeBody(configuration c: Configuration) -> some View {
        c.label.font(.app(size: 13, weight: .medium))
            .foregroundStyle(primary ? Theme.onAccent : Theme.text)
            .padding(.horizontal, 12).frame(height: 28)
            .background(primary ? Theme.accent : Theme.fill, in: RoundedRectangle(cornerRadius: 7))
            .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(primary ? .clear : Theme.line))
            .opacity(c.isPressed ? 0.7 : 1)
    }
}

struct ModeSwitch: View {
    let chat: Chat
    var body: some View {
        HStack(spacing: 2) { option("Question", .question); option("Agent", .agent) }
            .padding(2).background(Theme.fill, in: RoundedRectangle(cornerRadius: 8))
    }
    private func option(_ title: String, _ mode: AIOptions.Mode) -> some View {
        let on = chat.mode == mode
        return Button { if !on { chat.reconfigure { chat.mode = mode } } } label: {
            Text(title).font(.app(size: 12.5, weight: .medium)).foregroundStyle(on ? Theme.accent : Theme.muted)
                .padding(.horizontal, 11).frame(height: 24)
                .background(on ? Theme.accent.opacity(0.14) : .clear, in: RoundedRectangle(cornerRadius: 6)).contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// Fond de toutes les fenêtres.
struct Surface: View {
    var translucent = false
    var body: some View {
        LinearGradient(colors: [Theme.sky, Theme.background], startPoint: .top, endPoint: .bottom)
            .overlay { if Appearance.shared.mode != .black { RadialGradient(colors: [Theme.accent.opacity(Appearance.shared.isLight ? 0.07 : 0.10), .clear], center: .bottomTrailing, startRadius: 0, endRadius: 520) } }
            .opacity(translucent ? 0.84 : 1)
    }
}
