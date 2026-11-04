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
    static let background = color(0xF4F6F4, 0x151917)
    static let surface = color(0xFCFDFC, 0x1D221F)
    static let layer = color(0xECF0ED, 0x29302B)
    static let border = color(0xDCE3DE, 0x343D37)
    static let ink = color(0x18261E, 0xE7ECE8)
    static let muted = color(0x56655C, 0xA7B2AA)
    static let accent = color(0x059669, 0x10B981)
    static let good = Color(red: 0.063, green: 0.725, blue: 0.506)
    static let warning = Color(red: 0.961, green: 0.62, blue: 0.043)
    static let danger = Color(red: 0.937, green: 0.267, blue: 0.267)
    static let colors: [Color] = [
        color(0x4881A8, 0x7FAACE), color(0x437E72, 0x78B5A3),
        color(0xB3764F, 0xD29B72), color(0x8B73A5, 0xB4A0CC),
        color(0xAA8843, 0xC5A768), color(0xB36D77, 0xD49DA5),
        color(0x627584, 0x8FA2AF), color(0x79894E, 0xABBD83),
    ]
    static let spacing: CGFloat = 14, padding: CGFloat = 18, pagePadding: CGFloat = 22,
        radius: CGFloat = 12
    static let title = Font.system(size: 22, weight: .semibold)
    static let heading = Font.system(size: 14, weight: .semibold)
    static let bigNumber = Font.system(size: 28, weight: .semibold).monospacedDigit()
    static let label = Font.system(size: 12)
    static let small = Font.system(size: 11)
    static let mono = Font.system(size: 11, design: .monospaced)
    static let animation = Animation.easeOut(duration: 0.2)

    static func toolColor(_ source: SourceKind?) -> Color {
        guard let source else { return muted }
        switch source {
        case .codex: return colors[0]
        case .dsh: return colors[1]
        case .devinCLI, .devinDesktop: return colors[2]
        case .openCode: return colors[3]
        case .zcode: return colors[4]
        case .cursor: return colors[5]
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

enum ShortFormat {
    static func tokens(_ value: Int?) -> String {
        guard let value else { return "—" }
        let n = Double(value)
        for (divisor, suffix) in [(1e9, "B"), (1e6, "M"), (1e3, "K")] where n >= divisor {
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
