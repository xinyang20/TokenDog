import SwiftUI
import TokenDogCore

enum Theme {
    private static func color(_ light: UInt32, _ dark: UInt32) -> Color {
        Color(
            nsColor: NSColor(name: nil) { appearance in
                let value = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
                return NSColor(
                    srgbRed: CGFloat((value >> 16) & 255) / 255, green: CGFloat((value >> 8) & 255) / 255,
                    blue: CGFloat(value & 255) / 255, alpha: 1)
            })
    }
    static let background = color(0xF2F5F2, 0x101916)
    static let surface = color(0xFDFEFC, 0x1A2621)
    static let layer = color(0xEAF0EB, 0x25342D)
    static let border = color(0xD7E1D9, 0x34463A)
    static let ink = color(0x142920, 0xE7F2EA)
    static let muted = color(0x50665A, 0xA5BAAB)
    static let accent = color(0x086B4B, 0x74E6A6)
    static let selection = color(0xD7EEE0, 0x224A37)
    static let rail = color(0xEAF0E9, 0x14201A)
    static let good = color(0x08754A, 0x6BDBA0)
    static let warning = color(0x965619, 0xF1B879)
    static let danger = color(0xB33B4A, 0xFF92A1)
    static let heroStart = color(0x103D30, 0x103B2B)
    static let heroEnd = color(0x184B37, 0x1A513A)
    static let mint = Color(red: 0.66, green: 0.96, blue: 0.75)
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
    static func toolColor(_ source: SourceKind?) -> Color {
        switch source {
        case .codex: color(0x236EA8, 0x79BEFF)
        case .dsh: color(0x193765, 0x6489C1)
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
    case international = "K/M/B"
    case chinese = "千/万/亿"
}

@MainActor @Observable final class NumberDisplay {
    static let shared = NumberDisplay()
    var showsRemaining = DemoMode.defaults.bool(forKey: "quotaShowsRemaining") {
        didSet { DemoMode.defaults.set(showsRemaining, forKey: "quotaShowsRemaining") }
    }
    var quotaLabel: String { showsRemaining ? "剩余比例" : "已用比例" }
    func quotaPercent(_ used: Double) -> Double { showsRemaining ? max(0, 100 - used) : used }
    var units: TokenUnits {
        didSet { DemoMode.defaults.set(units.rawValue, forKey: "tokenUnits") }
    }
    private init() {
        units = DemoMode.defaults.string(forKey: "tokenUnits").flatMap(TokenUnits.init(rawValue:)) ?? .international
    }
}

enum ShortFormat {
    @MainActor static func tokens(_ value: Int?) -> String {
        tokens(value, units: NumberDisplay.shared.units)
    }
    static func tokens(_ value: Int?, units: TokenUnits) -> String {
        guard let value else { return "—" }
        let n = Double(value)
        let scales = units == .chinese ? [(1e8, "亿"), (1e4, "万"), (1e3, "千")] : [(1e9, "B"), (1e6, "M"), (1e3, "K")]
        for (divisor, suffix) in scales where n >= divisor {
            let d = n / divisor
            return d.formatted(
                .number.locale(Locale(identifier: "en_US")).precision(.significantDigits(3))) + suffix
        }
        return String(value)
    }

    static func money(_ amount: Double?, currency: String = "USD") -> String {
        guard let amount else { return "—" }
        let symbol = currency == "USD" ? "$" : (currency == "CNY" ? "¥" : currency + " ")
        if amount > 0 && amount < 0.01 { return "<" + symbol + "0.01" }
        return symbol + amount.formatted(.number.precision(.fractionLength(2)))
    }
    static func speed(_ value: Double?) -> String {
        value.map { $0.formatted(.number.precision(.fractionLength(0))) + " tok/s" } ?? "—"
    }
    static func latency(_ value: Double?) -> String {
        guard let value else { return "—" }
        if value >= 1000 {
            return (value / 1000).formatted(.number.precision(.fractionLength(1))) + " s"
        }
        return value.formatted(.number.precision(.fractionLength(0))) + " ms"
    }
    static func project(_ name: String) -> String {
        if name.isEmpty { return "未归属" }
        return name.contains("/") ? (name as NSString).lastPathComponent : name
    }
    static func model(_ name: String?) -> String {
        guard let name, !name.isEmpty else { return "模型未知" }
        return name == "codex-auto-review" ? "Codex 自动审查" : name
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
                .foregroundStyle(Theme.mint).background(Theme.heroStart, in: RoundedRectangle(cornerRadius: compact ? 8 : 11))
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
            .foregroundStyle(prominent ? Theme.mint : Theme.ink)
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
    private var appearance: (String, Color) {
        switch key {
        case "codex": ("terminal", Theme.toolColor(.codex))
        case "cursor": ("cursorarrow", Theme.toolColor(.cursor))
        case "go": ("chevron.left.forwardslash.chevron.right", Theme.toolColor(.openCode))
        case "deepSeek": ("waveform", Theme.toolColor(.dsh))
        case "devin": ("command", Theme.toolColor(.devinCLI))
        default: ("cube.transparent", Theme.toolColor(.zcode))
        }
    }
    var body: some View {
        Image(systemName: appearance.0).font(.system(size: 15, weight: .semibold)).foregroundStyle(appearance.1)
            .frame(width: 32, height: 32).background(appearance.1.opacity(0.12), in: RoundedRectangle(cornerRadius: 9))
            .accessibilityHidden(true)
    }
}
