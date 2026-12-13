import SwiftUI
import TokenDogCore

enum ThemePack: String, CaseIterable {
    case standard, absolutely, broadsheet, neon, terminal, minimal
    var title: String {
        switch self {
        case .standard: String(localized: "Certainly")
        case .absolutely: String(localized: "Absolutely")
        case .broadsheet: String(localized: "报刊")
        case .neon: String(localized: "霓虹")
        case .terminal: String(localized: "终端")
        case .minimal: String(localized: "极简")
        }
    }
}
enum AccentChoice: String, CaseIterable {
    case automatic, blue, terracotta, teal, violet, rose, amber, vermilion, green, graphite
    var label: String {
        switch self {
        case .automatic: String(localized: "随主题")
        case .blue: String(localized: "海蓝")
        case .terracotta: String(localized: "陶橙")
        case .teal: String(localized: "青碧")
        case .violet: String(localized: "紫罗兰")
        case .rose: String(localized: "玫瑰")
        case .amber: String(localized: "琥珀")
        case .vermilion: String(localized: "朱红")
        case .green: String(localized: "森绿")
        case .graphite: String(localized: "石墨")
        }
    }
}

enum DisplayAppearance: String, CaseIterable {
    case light, dark, system
    var title: String {
        switch self {
        case .light: String(localized: "浅色")
        case .dark: String(localized: "深色")
        case .system: String(localized: "跟随系统")
        }
    }
    var native: NSAppearance? {
        switch self {
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        case .system: nil
        }
    }
}

@MainActor @Observable final class AppearanceSettings {
    static let shared = AppearanceSettings()
    var pack: ThemePack {
        didSet { DemoMode.defaults.set(pack.rawValue, forKey: "themePack") }
    }
    var accentChoice: AccentChoice {
        didSet { DemoMode.defaults.set(accentChoice.rawValue, forKey: "accentChoice") }
    }
    var mode: DisplayAppearance {
        didSet {
            DemoMode.defaults.set(mode.rawValue, forKey: "displayAppearance")
            apply()
        }
    }
    private init() {
        pack = DemoMode.defaults.string(forKey: "themePack").flatMap(ThemePack.init(rawValue:)) ?? .standard
        accentChoice = DemoMode.defaults.string(forKey: "accentChoice").flatMap(AccentChoice.init(rawValue:)) ?? .automatic
        mode = DemoMode.defaults.string(forKey: "displayAppearance").flatMap(DisplayAppearance.init(rawValue:)) ?? .light
    }
    func apply() { NSApplication.shared.appearance = mode.native }
}

enum Theme {
    nonisolated private static func color(_ light: UInt32, _ dark: UInt32) -> Color {
        Color(
            nsColor: NSColor(name: nil) { appearance in
                let value = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
                return NSColor(
                    srgbRed: CGFloat((value >> 16) & 255) / 255, green: CGFloat((value >> 8) & 255) / 255,
                    blue: CGFloat(value & 255) / 255, alpha: 1)
            })
    }
    struct AccentPalette {
        let accent, selection, heroStart, heroEnd, heroAccent: Color
        private init(_ light: UInt32, _ dark: UInt32, selection: (UInt32, UInt32),
                     start: (UInt32, UInt32), end: (UInt32, UInt32), highlight: UInt32) {
            accent = Theme.color(light, dark)
            self.selection = Theme.color(selection.0, selection.1)
            heroStart = Theme.color(start.0, start.1)
            heroEnd = Theme.color(end.0, end.1)
            heroAccent = Theme.color(highlight, highlight)
        }
        static let blue = Self(0x2458C6, 0x94B7FF, selection: (0xE4EDFF, 0x273C61),
                               start: (0x122F63, 0x172B4E), end: (0x215297, 0x284574), highlight: 0xBAD7FF)
        static let terracotta = Self(0xA4492B, 0xEC9473, selection: (0xF6E4DA, 0x4E352B),
                                     start: (0x3D2A23, 0x332620), end: (0x774432, 0x57382C), highlight: 0xF6C2A8)
        static let teal = Self(0x096662, 0x78D6CB, selection: (0xDCF2EE, 0x19433E),
                               start: (0x123936, 0x112F30), end: (0x19615D, 0x184B49), highlight: 0x9CE9DA)
        static let violet = Self(0x6541A8, 0xC8AEFF, selection: (0xEDE6FB, 0x403156),
                                 start: (0x35244E, 0x2C233B), end: (0x5D4288, 0x4D396B), highlight: 0xDECBFF)
        static let rose = Self(0x99375C, 0xF3A4BD, selection: (0xF8E1E9, 0x512C3B),
                               start: (0x482536, 0x35232C), end: (0x803951, 0x603047), highlight: 0xFAC9D9)
        static let amber = Self(0x80540B, 0xEBC378, selection: (0xF7ECD6, 0x493C26),
                                start: (0x40311B, 0x30291F), end: (0x695128, 0x514029), highlight: 0xF4D79A)
        static let vermilion = Self(0xA8321C, 0xF4917A, selection: (0xF6E0DA, 0x4F2A22),
                                    start: (0x3A1A13, 0x2E1712), end: (0x7A2A1A, 0x5A2418), highlight: 0xFFC2B3)
        static let green = Self(0x2F6B2A, 0x8FD18A, selection: (0xE0F0DC, 0x22401F),
                                start: (0x173418, 0x142A15), end: (0x2D5A2A, 0x254A23), highlight: 0xB8E8B0)
        static let graphite = Self(0x3A3D42, 0xD5D8DD, selection: (0xE7E8EA, 0x34373C),
                                   start: (0x1B1C1F, 0x222428), end: (0x34363B, 0x3A3D42), highlight: 0xE6E8EB)
        static let codex = Self(0x0169CC, 0x4DA3FF, selection: (0xE6F0FB, 0x0F2A47),
                                start: (0x181818, 0x262626), end: (0x2E2E2E, 0x383838), highlight: 0x8CC4FF)
        static let neon = Self(0x8A22C9, 0xD59CFF, selection: (0xF1E4FD, 0x3D1F5E),
                               start: (0x22104A, 0x1B0E3C), end: (0x5B1B7A, 0x4A1866), highlight: 0xF0C8FF)
        static let phosphor = Self(0x8A5A00, 0xF2B544, selection: (0xF5EAD0, 0x3A2F15),
                                   start: (0x14181B, 0x1E2428), end: (0x232A2F, 0x2A3238), highlight: 0xF2B544)
        static let minimal = Self(0x2458C6, 0x8FB2FF, selection: (0xE4EDFF, 0x1D2C4D),
                                  start: (0x1F4FB8, 0x1D3E8A), end: (0x1F4FB8, 0x1D3E8A), highlight: 0xFFFFFF)
    }

    struct PackStyle {
        let background, surface, layer, border, ink, muted, rail, good, warning, danger: Color
        let accent: AccentPalette
        let titleDesign, numberDesign: Font.Design
        let radius: CGFloat
        typealias Tone = (UInt32, UInt32)
        fileprivate init(background: Tone, surface: Tone, layer: Tone, border: Tone, ink: Tone, muted: Tone, rail: Tone,
                         good: Tone, warning: Tone, danger: Tone, accent: AccentPalette,
                         titleDesign: Font.Design, numberDesign: Font.Design, radius: CGFloat) {
            (self.background, self.surface, self.layer, self.border) = (Theme.color(background.0, background.1),
                Theme.color(surface.0, surface.1), Theme.color(layer.0, layer.1), Theme.color(border.0, border.1))
            (self.ink, self.muted, self.rail) = (Theme.color(ink.0, ink.1), Theme.color(muted.0, muted.1), Theme.color(rail.0, rail.1))
            (self.good, self.warning, self.danger) = (Theme.color(good.0, good.1), Theme.color(warning.0, warning.1), Theme.color(danger.0, danger.1))
            (self.accent, self.titleDesign, self.numberDesign, self.radius) = (accent, titleDesign, numberDesign, radius)
        }
    }
    private static let certainly = PackStyle(
        background: (0xFFFFFF, 0x111111), surface: (0xFFFFFF, 0x1A1A1A), layer: (0xF0F0F0, 0x262626),
        border: (0xDDDDDD, 0x333333), ink: (0x0D0D0D, 0xFCFCFC), muted: (0x5D5D5D, 0xA8A8A8), rail: (0xF5F5F5, 0x0A0A0A),
        good: (0x266897, 0x92BEDC), warning: (0x965619, 0xF1B879), danger: (0xB33B4A, 0xFF92A1),
        accent: .codex, titleDesign: .default, numberDesign: .default, radius: 14)
    private static let absolutely = PackStyle(
        background: (0xFAF9F5, 0x262624), surface: (0xFFFFFF, 0x30302E), layer: (0xF0EEE6, 0x3A3936),
        border: (0xDEDCD1, 0x4A4944), ink: (0x141413, 0xFAF9F5), muted: (0x5E5D59, 0xC2C0B6), rail: (0xF5F4ED, 0x1F1E1D),
        good: (0x586D45, 0xB1C89E), warning: (0x8A521C, 0xEDB977), danger: (0xA03F42, 0xF59896),
        accent: .terracotta, titleDesign: .serif, numberDesign: .rounded, radius: 15)
    private static let broadsheet = PackStyle(
        background: (0xF4EEE1, 0x1A1714), surface: (0xFBF7EE, 0x24201B), layer: (0xEAE2D0, 0x302A23),
        border: (0xCFC4AE, 0x463E33), ink: (0x1F1A14, 0xF2EADB), muted: (0x5C5246, 0xB8AC98), rail: (0xEDE6D6, 0x14120F),
        good: (0x2D5A7B, 0x8DB6D6), warning: (0x8C5A12, 0xE3B26A), danger: (0x9B2335, 0xF0948A),
        accent: .vermilion, titleDesign: .serif, numberDesign: .serif, radius: 4)
    private static let neon = PackStyle(
        background: (0xF6F3FF, 0x0B0920), surface: (0xFFFFFF, 0x161230), layer: (0xECE6FB, 0x221C45),
        border: (0xD3C9F0, 0x3A3170), ink: (0x1A1433, 0xF4F1FF), muted: (0x5A5378, 0xB4ACD6), rail: (0xEFEAFD, 0x080616),
        good: (0x1F6FA8, 0x7CC4FF), warning: (0x8F5A00, 0xFFC46B), danger: (0xB0245E, 0xFF8FB8),
        accent: .neon, titleDesign: .rounded, numberDesign: .rounded, radius: 18)
    private static let terminal = PackStyle(
        background: (0xF5F3EC, 0x0D1012), surface: (0xFCFBF7, 0x14181B), layer: (0xE8E4D8, 0x1E2428),
        border: (0xCBC5B5, 0x2E363E), ink: (0x1C2024, 0xE7E3D4), muted: (0x545C63, 0x93A0AA), rail: (0xECE9DF, 0x090B0D),
        good: (0x2E7D32, 0x7FD99A), warning: (0x9A5B13, 0xF29C6B), danger: (0xB3261E, 0xFF8F86),
        accent: .phosphor, titleDesign: .monospaced, numberDesign: .monospaced, radius: 6)
    private static let minimal = PackStyle(
        background: (0xFFFFFF, 0x000000), surface: (0xFFFFFF, 0x0E0F11), layer: (0xF2F3F5, 0x1B1C1F),
        border: (0xD9DCE1, 0x2A2C31), ink: (0x111316, 0xF5F6F7), muted: (0x5E636B, 0x9EA3AB), rail: (0xF7F8F9, 0x08090A),
        good: (0x266897, 0x92BEDC), warning: (0x965619, 0xF1B879), danger: (0xB33B4A, 0xFF92A1),
        accent: .minimal, titleDesign: .rounded, numberDesign: .rounded, radius: 12)
    static func style(for pack: ThemePack) -> PackStyle {
        switch pack {
        case .standard: certainly
        case .absolutely: absolutely
        case .broadsheet: broadsheet
        case .neon: neon
        case .terminal: terminal
        case .minimal: minimal
        }
    }
    @MainActor private static var current: PackStyle { style(for: AppearanceSettings.shared.pack) }
    @MainActor static var background: Color { current.background }
    @MainActor static var surface: Color { current.surface }
    @MainActor static var layer: Color { current.layer }
    @MainActor static var border: Color { current.border }
    @MainActor static var ink: Color { current.ink }
    @MainActor static var muted: Color { current.muted }

    @MainActor static func palette(for choice: AccentChoice) -> AccentPalette {
        switch choice {
        case .automatic: current.accent
        case .blue: .blue
        case .terracotta: .terracotta
        case .teal: .teal
        case .violet: .violet
        case .rose: .rose
        case .amber: .amber
        case .vermilion: .vermilion
        case .green: .green
        case .graphite: .graphite
        }
    }
    @MainActor private static var palette: AccentPalette { palette(for: AppearanceSettings.shared.accentChoice) }
    @MainActor static var accent: Color { palette.accent }
    @MainActor static var selection: Color { palette.selection }
    @MainActor static var heroStart: Color { palette.heroStart }
    @MainActor static var heroEnd: Color { palette.heroEnd }
    @MainActor static var heroAccent: Color { palette.heroAccent }
    @MainActor static var rail: Color { current.rail }
    @MainActor static var good: Color { current.good }
    @MainActor static var warning: Color { current.warning }
    @MainActor static var danger: Color { current.danger }
    static let onHero = Color.white
    static let notchSurface = Color.black
    static let colors: [Color] = [
        color(0x316E99, 0x80C0EC), color(0x007D5C, 0x64D4AF),
        color(0xAD652D, 0xEDB07E), color(0x7860A5, 0xC2A6EB),
        color(0x93812B, 0xD6CA76), color(0xAD5466, 0xF0A3B7),
        color(0x426E7C, 0x8FBBC9), color(0x637C3C, 0xB9D886)]
    static let spacing: CGFloat = 16, padding: CGFloat = 18, pagePadding: CGFloat = 24
    @MainActor static var radius: CGFloat { current.radius }
    @MainActor static var numberDesign: Font.Design { current.numberDesign }
    @MainActor static var title: Font {
        .system(size: 27, weight: current.titleDesign == .serif ? .semibold : .bold, design: current.titleDesign)
    }
    @MainActor static var sheetTitle: Font {
        .system(size: 19, weight: current.titleDesign == .serif ? .semibold : .bold, design: current.titleDesign)
    }
    static let heading = Font.system(size: 15, weight: .semibold)
    @MainActor static var bigNumber: Font { .system(size: 28, weight: .semibold, design: current.numberDesign).monospacedDigit() }
    static let body = Font.system(size: 13)
    static let label = Font.system(size: 12)
    static let small = Font.system(size: 11)
    static let mono = Font.system(size: 11, design: .monospaced)
    static let animation = Animation.easeOut(duration: 0.16)

    // Vendor colors remain stable when the application theme changes.
    static let reservedAnthropicColor = color(0xAD5329, 0xF3A377)
    @MainActor static func toolColor(_ source: SourceKind?) -> Color {
        switch source {
        case .codex: color(0x236EA8, 0x79BEFF)
        case .dsh: color(0x193765, 0x6489C1)
        case .droid: color(0x96471A, 0xF19859)
        case .devinCLI, .devinDesktop: color(0x83858B, 0xC0C3C9)
        case .openCode: color(0x7952A5, 0xC3A1ED)
        case .zcode: color(0x484C54, 0x858994)
        case .cursor: color(0x191A1D, 0xF3F3F3)
        case .antigravity: color(0x3161AE, 0x90B4F1)
        case .claude: reservedAnthropicColor
        case nil: muted
        }
    }
    static func symbol(_ source: SourceKind?) -> String {
        switch source {
        case .codex: "terminal"
        case .dsh: "waveform"
        case .droid: "shippingbox"
        case .devinCLI, .devinDesktop: "command"
        case .openCode: "chevron.left.forwardslash.chevron.right"
        case .zcode: "sparkles"
        case .cursor: "cursorarrow"
        case .antigravity: "sparkles"
        case .claude: "asterisk"
        case nil: "square.grid.2x2"
        }
    }
    static func modelColor(_ model: String) -> Color {
        // Stable palette assignments across launches.
        let index = model.utf8.reduce(0) { ($0 * 31 + Int($1)) % 251 }
        return colors[index % colors.count]
    }
}

enum TokenUnits: String, CaseIterable {
    case international, chinese

    static func preferred(for language: String) -> Self {
        language == "zh-Hans" || language == "zh-Hant" ? .chinese : .international
    }
    var title: String {
        switch self {
        case .international: String(localized: "K/M/B")
        case .chinese: String(localized: "千/万/亿")
        }
    }
}

@MainActor @Observable final class NumberDisplay {
    static let shared = NumberDisplay()
    var showsRemaining = DemoMode.defaults.bool(forKey: "quotaShowsRemaining") {
        didSet { DemoMode.defaults.set(showsRemaining, forKey: "quotaShowsRemaining") }
    }
    var quotaLabel: String { showsRemaining ? String(localized: "剩余比例") : String(localized: "已用比例") }
    func quotaPercent(_ used: Double) -> Double { showsRemaining ? max(0, 100 - used) : used }
    var units: TokenUnits {
        didSet { DemoMode.defaults.set(units.rawValue, forKey: "tokenUnits") }
    }
    private init() {
        units = DemoMode.defaults.string(forKey: "tokenUnits").flatMap(TokenUnits.init(rawValue:)) ?? .preferred(for: AppLanguage.current)
    }
}

enum ShortFormat {
    @MainActor static func tokens(_ value: Int?) -> String {
        tokens(value, units: NumberDisplay.shared.units)
    }
    static func tokens(_ value: Int?, units: TokenUnits) -> String {
        guard let value else { return "—" }
        let n = Double(value)
        let scales = units == .chinese ? [(1e8, String(localized: "亿")), (1e4, String(localized: "万")), (1e3, String(localized: "千"))] : [(1e9, "B"), (1e6, "M"), (1e3, "K")]
        for (divisor, suffix) in scales where n >= divisor {
            let d = n / divisor
            return d.formatted(
                .number.locale(AppLanguage.locale).precision(.significantDigits(3))) + suffix
        }
        return String(value)
    }

    static func money(_ amount: Double?, currency: String = "USD") -> String {
        guard let amount else { return "—" }
        if amount > 0 && amount < 0.01 { return "<" + money(0.01, currency: currency) }
        return amount.formatted(.currency(code: currency).presentation(.narrow).precision(.fractionLength(2)).locale(AppLanguage.locale))
    }
    static func speed(_ value: Double?) -> String {
        value.map { $0.formatted(.number.locale(AppLanguage.locale).precision(.fractionLength(0))) + " tok/s" } ?? "—"
    }
    static func latency(_ value: Double?) -> String {
        guard let value else { return "—" }
        if value >= 1000 {
            return (value / 1000).formatted(.number.locale(AppLanguage.locale).precision(.fractionLength(1))) + " s"
        }
        return value.formatted(.number.locale(AppLanguage.locale).precision(.fractionLength(0))) + " ms"
    }
    static func project(_ name: String) -> String {
        if name.isEmpty { return String(localized: "未归属") }
        return name.contains("/") ? (name as NSString).lastPathComponent : name
    }
    static func model(_ name: String?) -> String {
        guard let name, !name.isEmpty else { return String(localized: "模型未知") }
        return name
    }
}

struct Card<Content: View>: View {
    @Environment(\.displayScale) private var scale
    @ViewBuilder var content: () -> Content
    init(@ViewBuilder content: @escaping () -> Content) { self.content = content }
    var body: some View {
        content().frame(maxWidth: .infinity, alignment: .leading).padding(Theme.padding)
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.radius))
            .overlay {
                RoundedRectangle(cornerRadius: Theme.radius).strokeBorder(Theme.border, lineWidth: 1 / max(1, scale))
            }
    }
}

struct SectionHeading: View {
    let title: String
    var detail: String?
    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(Theme.heading).foregroundStyle(Theme.ink)
            if let detail { Text(detail).font(Theme.small).foregroundStyle(Theme.muted) }
        }
    }
}

struct PageHeading: View {
    let title: String
    let subtitle: String
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(Theme.title).foregroundStyle(Theme.ink)
            Text(subtitle).font(Theme.label).foregroundStyle(Theme.muted)
        }
    }
}

struct BrandLockup: View {
    var compact = false
    var body: some View {
        HStack(spacing: 9) {
            Image(nsImage: TokenDogMark.image)
                .resizable().scaledToFit().padding(compact ? 5 : 8)
                .frame(width: compact ? 26 : 36, height: compact ? 26 : 36)
                .foregroundStyle(Theme.heroAccent).background(Theme.heroStart, in: RoundedRectangle(cornerRadius: compact ? 8 : 11))
            Text("TokenDog").font(.system(size: compact ? 15 : 20, weight: .bold, design: .rounded))
                .lineLimit(1).minimumScaleFactor(0.82).foregroundStyle(Theme.ink)
        }.accessibilityElement(children: .combine)
    }
}

struct NavigationItem: View {
    let title: String
    let icon: String
    let selected: Bool
    let action: () -> Void
    @State private var hovering = false
    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: icon).font(.system(size: 14, weight: selected ? .semibold : .medium)).frame(width: 22)
                Text(title).font(.system(size: 13, weight: selected ? .semibold : .regular))
                    .lineLimit(1).minimumScaleFactor(0.8)
                Spacer(minLength: 0)
                if selected { Capsule().fill(Theme.accent).frame(width: 4, height: 16) }
            }
            .foregroundStyle(selected ? Theme.accent : Theme.ink)
            .padding(.horizontal, 10).frame(height: 36).contentShape(Rectangle())
            .background(selected ? Theme.selection : hovering ? Theme.layer : .clear, in: RoundedRectangle(cornerRadius: 9))
        }.buttonStyle(.plain).onHover { hovering = $0 }.accessibilityAddTraits(selected ? .isSelected : [])
    }
}

struct DashboardButton: ButtonStyle {
    var prominent = false
    var destructive = false
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(Theme.label.weight(.semibold))
            .padding(.horizontal, 10).padding(.vertical, 6)
            .foregroundStyle(prominent ? Theme.heroAccent : destructive ? Theme.danger : Theme.ink)
            .background(prominent ? Theme.heroStart : Theme.layer, in: RoundedRectangle(cornerRadius: 8))
            .opacity(enabled ? (configuration.isPressed ? 0.68 : 1) : 0.45)
            .contentShape(Rectangle())
    }
}

struct SegmentStrip<Value: Hashable>: View {
    let options: [Value]
    @Binding var value: Value
    let disabled: (Value) -> Bool
    let accessibility: ((Value) -> String)?
    let icon: ((Value) -> String)?
    let name: (Value) -> String
    init(options: [Value], value: Binding<Value>, disabled: @escaping (Value) -> Bool = { _ in false },
         accessibility: ((Value) -> String)? = nil, icon: ((Value) -> String)? = nil, name: @escaping (Value) -> String) {
        self.options = options
        _value = value
        self.disabled = disabled
        self.accessibility = accessibility
        self.icon = icon
        self.name = name
    }
    var body: some View {
        HStack(spacing: 2) {
            ForEach(options, id: \.self) { option in
                let off = disabled(option)
                Button { value = option } label: {
                    Group {
                        if let icon { Image(systemName: icon(option)).font(.system(size: 11, weight: value == option ? .semibold : .regular)).frame(width: 16) }
                        else { Text(name(option)).font(Theme.small.weight(value == option ? .semibold : .regular)) }
                    }
                        .padding(.horizontal, 9).frame(height: 25)
                        .foregroundStyle(value == option ? Theme.accent : Theme.muted)
                        .opacity(off ? 0.45 : 1)
                        .background(value == option ? Theme.surface : .clear, in: RoundedRectangle(cornerRadius: 6))
                        .contentShape(Rectangle())
                }.buttonStyle(.plain).disabled(off)
                    .help(icon == nil ? "" : name(option))
                    .accessibilityLabel(accessibility?(option) ?? name(option))
                    .accessibilityAddTraits(value == option ? .isSelected : [])
            }
        }.padding(3).background(Theme.layer, in: RoundedRectangle(cornerRadius: 8)).fixedSize()
    }
}

struct SignalBar: View {
    let ratio: Double
    var color = Theme.accent
    var height: CGFloat = 5
    var body: some View {
        GeometryReader { area in
            Capsule().fill(Theme.layer)
                .overlay(alignment: .leading) {
                    Capsule().fill(color).frame(width: area.size.width * max(0, min(1, ratio)))
                }
        }.frame(height: height).accessibilityHidden(true)
    }
}

struct MetricRibbon: View {
    struct Item { let label: String; let value: String; let icon: String; var help: String = "" }
    let items: [Item]
    var body: some View {
        // The marks leave first when the items no longer fit side by side. After that the names wrap.
        ViewThatFits(in: .horizontal) {
            row(marks: true)
            row(marks: false)
        }.padding(.horizontal, 14).padding(.vertical, 11).background(Theme.surface, in: RoundedRectangle(cornerRadius: 12))
            .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(Theme.border, lineWidth: 0.6) }
    }
    private func row(marks: Bool) -> some View {
        HStack(alignment: .bottom, spacing: 0) {
            ForEach(Array(items.enumerated()), id: \.offset) { index, item in
                if index > 0 { Rectangle().fill(Theme.border).frame(width: 1, height: 30).padding(.horizontal, marks ? 12 : 9) }
                HStack(alignment: .bottom, spacing: 9) {
                    if marks {
                        Image(systemName: item.icon).foregroundStyle(Theme.accent).frame(width: 30, height: 30)
                            .background(Theme.selection, in: RoundedRectangle(cornerRadius: 8))
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.label).font(Theme.small).foregroundStyle(Theme.muted).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                        // With the marks shown every value has the room it needs, so none is cut short.
                        Text(item.value).font(.system(size: 18, weight: .semibold, design: Theme.numberDesign)).monospacedDigit()
                            .foregroundStyle(Theme.ink).lineLimit(1).minimumScaleFactor(0.75).fixedSize(horizontal: marks, vertical: false)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).help(item.help.isEmpty ? item.value : item.help)
            }
        }
    }
}

extension View {
    func ledgerTableStyle(minimumRowHeight: CGFloat = 36) -> some View {
        self.tableStyle(.inset(alternatesRowBackgrounds: false))
            .environment(\.defaultMinListRowHeight, minimumRowHeight)
            .scrollContentBackground(.hidden)
            .background(Theme.surface)
            .clipShape(RoundedRectangle(cornerRadius: 11))
            .overlay { RoundedRectangle(cornerRadius: 11).strokeBorder(Theme.border, lineWidth: 0.7).allowsHitTesting(false) }
    }
}

struct ProviderTile: View {
    let key: String
    var size: CGFloat = 32
    var body: some View {
        switch key {
        case "factory": SourceBrandMark(source: .droid, size: size)
        case "codex": SourceBrandMark(source: .codex, size: size)
        case "cursor": SourceBrandMark(source: .cursor, size: size)
        case "antigravity", "googleCredits": SourceBrandMark(source: .antigravity, size: size)
        case "claude": SourceBrandMark(source: .claude, size: size)
        case "go": SourceBrandMark(source: .openCode, size: size)
        case "devin": SourceBrandMark(source: .devinDesktop, size: size)
        case "deepSeek": SourceBrandMark(source: .dsh, wordmark: "DS", size: size)
        default: SourceBrandMark(source: .zcode, wordmark: "GLM", size: size)
        }
    }
}
