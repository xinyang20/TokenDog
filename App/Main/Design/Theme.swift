import SwiftUI
import TokenDogCore

enum ThemePack: String, CaseIterable {
    case standard, absolutely
    var title: String {
        switch self {
        case .standard: String(localized: "默认")
        case .absolutely: String(localized: "Absolutely")
        }
    }
}
enum AccentChoice: String, CaseIterable {
    case automatic, blue, terracotta, teal, violet, rose, amber
    var label: String {
        switch self {
        case .automatic: String(localized: "随主题")
        case .blue: String(localized: "海蓝")
        case .terracotta: String(localized: "陶橙")
        case .teal: String(localized: "青碧")
        case .violet: String(localized: "紫罗兰")
        case .rose: String(localized: "玫瑰")
        case .amber: String(localized: "琥珀")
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
    private struct Pair {
        let standard: Color, absolutely: Color
        init(_ l: UInt32, _ d: UInt32, _ al: UInt32, _ ad: UInt32) {
            standard = Theme.color(l, d); absolutely = Theme.color(al, ad)
        }
        @MainActor var current: Color { AppearanceSettings.shared.pack == .standard ? standard : absolutely }
    }
    private static let backgroundPair = Pair(0xFFFFFF, 0x111720, 0xFAF9F5, 0x141413)
    @MainActor static var background: Color { backgroundPair.current }
    private static let surfacePair = Pair(0xFFFFFF, 0x1C2532, 0xFFFEF9, 0x20201E)
    @MainActor static var surface: Color { surfacePair.current }
    private static let layerPair = Pair(0xEDF2F8, 0x293545, 0xE8E6DC, 0x30302C)
    @MainActor static var layer: Color { layerPair.current }
    private static let borderPair = Pair(0xCED8E5, 0x404E60, 0xD6D2C6, 0x474640)
    @MainActor static var border: Color { borderPair.current }
    private static let inkPair = Pair(0x152336, 0xEBF2FC, 0x141413, 0xFAF9F5)
    @MainActor static var ink: Color { inkPair.current }
    private static let mutedPair = Pair(0x526276, 0xB5C2D2, 0x615D54, 0xB0AEA5)
    @MainActor static var muted: Color { mutedPair.current }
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
        static let terracotta = Self(0x98432D, 0xF5AA8F, selection: (0xF4E2D9, 0x50362D),
                                     start: (0x472D26, 0x372822), end: (0x774432, 0x57382C), highlight: 0xF6C2A8)
        static let teal = Self(0x096662, 0x78D6CB, selection: (0xDCF2EE, 0x19433E),
                               start: (0x123936, 0x112F30), end: (0x19615D, 0x184B49), highlight: 0x9CE9DA)
        static let violet = Self(0x6541A8, 0xC8AEFF, selection: (0xEDE6FB, 0x403156),
                                 start: (0x35244E, 0x2C233B), end: (0x5D4288, 0x4D396B), highlight: 0xDECBFF)
        static let rose = Self(0x99375C, 0xF3A4BD, selection: (0xF8E1E9, 0x512C3B),
                               start: (0x482536, 0x35232C), end: (0x803951, 0x603047), highlight: 0xFAC9D9)
        static let amber = Self(0x80540B, 0xEBC378, selection: (0xF7ECD6, 0x493C26),
                                start: (0x40311B, 0x30291F), end: (0x695128, 0x514029), highlight: 0xF4D79A)
    }

    @MainActor static func palette(for choice: AccentChoice) -> AccentPalette {
        switch choice {
        case .automatic: AppearanceSettings.shared.pack == .standard ? .blue : .terracotta
        case .blue: .blue
        case .terracotta: .terracotta
        case .teal: .teal
        case .violet: .violet
        case .rose: .rose
        case .amber: .amber
        }
    }
    @MainActor private static var palette: AccentPalette { palette(for: AppearanceSettings.shared.accentChoice) }
    @MainActor static var accent: Color { palette.accent }
    @MainActor static var selection: Color { palette.selection }
    @MainActor static var heroStart: Color { palette.heroStart }
    @MainActor static var heroEnd: Color { palette.heroEnd }
    @MainActor static var heroAccent: Color { palette.heroAccent }
    private static let railPair = Pair(0xF4F7FB, 0x151E2A, 0xF3F1E9, 0x191918)
    @MainActor static var rail: Color { railPair.current }
    private static let goodPair = Pair(0x266897, 0x92BEDC, 0x586D45, 0xB1C89E)
    @MainActor static var good: Color { goodPair.current }
    private static let warningPair = Pair(0x965619, 0xF1B879, 0x8A521C, 0xEDB977)
    @MainActor static var warning: Color { warningPair.current }
    private static let dangerPair = Pair(0xB33B4A, 0xFF92A1, 0xA03F42, 0xF59896)
    @MainActor static var danger: Color { dangerPair.current }
    static let onHero = Color.white
    static let notchSurface = Color.black
    static let notchAccent = Color.white
    static let colors: [Color] = [
        color(0x316E99, 0x80C0EC), color(0x007D5C, 0x64D4AF),
        color(0xAD652D, 0xEDB07E), color(0x7860A5, 0xC2A6EB),
        color(0x93812B, 0xD6CA76), color(0xAD5466, 0xF0A3B7),
        color(0x426E7C, 0x8FBBC9), color(0x637C3C, 0xB9D886)]
    static let spacing: CGFloat = 16, padding: CGFloat = 18, pagePadding: CGFloat = 24, radius: CGFloat = 15
    static let title = Font.system(size: 27, weight: .bold, design: .rounded)
    static let heading = Font.system(size: 15, weight: .semibold)
    static let bigNumber = Font.system(size: 28, weight: .semibold, design: .rounded).monospacedDigit()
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
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(Theme.label.weight(.semibold))
            .padding(.horizontal, 10).padding(.vertical, 6)
            .foregroundStyle(prominent ? Theme.heroAccent : Theme.ink)
            .background(prominent ? Theme.heroStart : Theme.layer, in: RoundedRectangle(cornerRadius: 8))
            .opacity(enabled ? (configuration.isPressed ? 0.68 : 1) : 0.45)
            .contentShape(Rectangle())
    }
}

struct SegmentStrip<Value: Hashable>: View {
    let options: [Value]
    @Binding var value: Value
    let name: (Value) -> String
    var body: some View {
        HStack(spacing: 2) {
            ForEach(options, id: \.self) { option in
                Button { value = option } label: {
                    Text(name(option)).font(Theme.small.weight(value == option ? .semibold : .regular))
                        .padding(.horizontal, 9).frame(height: 25)
                        .foregroundStyle(value == option ? Theme.accent : Theme.muted)
                        .background(value == option ? Theme.surface : .clear, in: RoundedRectangle(cornerRadius: 6))
                        .contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityAddTraits(value == option ? .isSelected : [])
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
        HStack(spacing: 0) {
            ForEach(Array(items.enumerated()), id: \.offset) { index, item in
                if index > 0 { Rectangle().fill(Theme.border).frame(width: 1, height: 30).padding(.horizontal, 12) }
                HStack(spacing: 9) {
                    Image(systemName: item.icon).foregroundStyle(Theme.accent).frame(width: 30, height: 30)
                        .background(Theme.selection, in: RoundedRectangle(cornerRadius: 8))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.label).font(Theme.small).foregroundStyle(Theme.muted)
                        Text(item.value).font(.system(size: 18, weight: .semibold, design: .rounded)).monospacedDigit()
                            .foregroundStyle(Theme.ink).lineLimit(1).minimumScaleFactor(0.75)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).help(item.help.isEmpty ? item.value : item.help)
            }
        }.padding(.horizontal, 14).padding(.vertical, 11).background(Theme.surface, in: RoundedRectangle(cornerRadius: 12))
            .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(Theme.border, lineWidth: 0.6) }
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
    var body: some View {
        switch key {
        case "factory": SourceBrandMark(source: .droid, size: 32)
        case "codex": SourceBrandMark(source: .codex, size: 32)
        case "cursor": SourceBrandMark(source: .cursor, size: 32)
        case "go": SourceBrandMark(source: .openCode, size: 32)
        case "devin": SourceBrandMark(source: .devinDesktop, size: 32)
        case "deepSeek": SourceBrandMark(source: nil, wordmark: "DS", size: 32)
        default: SourceBrandMark(source: nil, wordmark: "GLM", size: 32)
        }
    }
}
