import SwiftUI

enum ShareCardStyle: String, CaseIterable, Codable, Sendable {
    case broadsheet, neon, terminal, minimal, receipt
    var title: String {
        switch self {
        case .broadsheet: String(localized: "报刊")
        case .neon: String(localized: "霓虹")
        case .terminal: String(localized: "终端")
        case .minimal: String(localized: "极简")
        case .receipt: String(localized: "账单")
        }
    }
}

enum ShareRankBasis: String, CaseIterable, Codable, Sendable {
    case tokens, cost
    var title: String { self == .tokens ? "Token" : String(localized: "金额") }
}

enum ShareCardSize: String, CaseIterable, Codable, Sendable {
    case portrait, square, story
    var title: String {
        switch self {
        case .portrait: String(localized: "竖版 4:5")
        case .square: String(localized: "方形 1:1")
        case .story: String(localized: "长图 9:16")
        }
    }
    var points: CGSize {
        switch self {
        case .portrait: CGSize(width: 1080, height: 1350)
        case .square: CGSize(width: 1080, height: 1080)
        case .story: CGSize(width: 1080, height: 1920)
        }
    }
}

enum ShareAccent: String, CaseIterable, Codable, Sendable {
    case style, blue, terracotta, teal, violet, rose, amber, vermilion, green, graphite
    var title: String {
        switch self {
        case .style: String(localized: "风格默认")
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
    var hues: (light: UInt32, dark: UInt32)? {
        switch self {
        case .style: nil
        case .blue: (0x2458C6, 0x94B7FF)
        case .terracotta: (0xA4492B, 0xEC9473)
        case .teal: (0x096662, 0x78D6CB)
        case .violet: (0x6541A8, 0xC8AEFF)
        case .rose: (0x99375C, 0xF3A4BD)
        case .amber: (0x80540B, 0xEBC378)
        case .vermilion: (0xA8321C, 0xF4917A)
        case .green: (0x2F6B2A, 0x8FD18A)
        case .graphite: (0x3A3D42, 0xD5D8DD)
        }
    }
}

struct SharePalette: Sendable {
    let dark: Bool
    let background: UInt32, backgroundEnd: UInt32, surface: UInt32
    let ink: UInt32, muted: UInt32, rule: UInt32, accent: UInt32

    init(style: ShareCardStyle, accent choice: ShareAccent) {
        let base: (Bool, UInt32, UInt32, UInt32, UInt32, UInt32, UInt32, UInt32) = switch style {
        case .broadsheet: (false, 0xF6F1E6, 0xF6F1E6, 0xEDE5D3, 0x1F1A14, 0x5C5246, 0xB3A894, 0xA8321C)
        case .neon: (true, 0x0B0920, 0x22104A, 0x1A1538, 0xF4F1FF, 0xB4ACD6, 0x3A3170, 0xD59CFF)
        case .terminal: (true, 0x0D1012, 0x0D1012, 0x171B1F, 0xE7E3D4, 0x93A0AA, 0x2E363E, 0xF2B544)
        case .minimal: (false, 0xFFFFFF, 0xFFFFFF, 0xF2F3F5, 0x111316, 0x5E636B, 0xD9DCE1, 0x2458C6)
        case .receipt: (false, 0x22344C, 0x7A5A48, 0xF8F5EE, 0x1A1A1A, 0x5A564E, 0xB8B1A3, 0x1F3F8F)
        }
        (dark, background, backgroundEnd, surface, ink, muted, rule) = (base.0, base.1, base.2, base.3, base.4, base.5, base.6)
        accent = choice.hues.map { base.0 ? $0.dark : $0.light } ?? base.7
    }

    static func color(_ rgb: UInt32, _ opacity: Double = 1) -> Color {
        Color(.sRGB, red: Double((rgb >> 16) & 255) / 255, green: Double((rgb >> 8) & 255) / 255,
              blue: Double(rgb & 255) / 255, opacity: opacity)
    }
    var backgroundColor: Color { Self.color(background) }
    var backgroundEndColor: Color { Self.color(backgroundEnd) }
    var surfaceColor: Color { Self.color(surface) }
    var inkColor: Color { Self.color(ink) }
    var mutedColor: Color { Self.color(muted) }
    var ruleColor: Color { Self.color(rule) }
    var accentColor: Color { Self.color(accent) }
    var slices: [Color] { [1, 0.7, 0.45, 0.25].map { Self.color(accent, $0) } }

    static func contrast(_ a: UInt32, _ b: UInt32) -> Double {
        func luminance(_ rgb: UInt32) -> Double {
            func linearChannel(shift: Int) -> Double {
                let value = Double((rgb >> shift) & 0xFF) / 255.0
                return value <= 0.03928 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
            }
            return 0.2126 * linearChannel(shift: 16) + 0.7152 * linearChannel(shift: 8) + 0.0722 * linearChannel(shift: 0)
        }
        let (x, y) = (luminance(a), luminance(b))
        return (max(x, y) + 0.05) / (min(x, y) + 0.05)
    }
}

struct ShareCardOptions: Codable, Equatable, Sendable {
    var style = ShareCardStyle.broadsheet
    var size = ShareCardSize.portrait
    var accent = ShareAccent.style
    var name = ""
    var showsCost = true
    var showsModels = true
    var showsTools = true
    var showsProjects = false
    var showsTrend = true
    var showsInsight = true
    var showsMoreStats = true
    var showsToolModels = true
    var rankBasis = ShareRankBasis.tokens

    init() {}
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let base = Self()
        style = try c.decodeIfPresent(ShareCardStyle.self, forKey: .style) ?? base.style
        size = try c.decodeIfPresent(ShareCardSize.self, forKey: .size) ?? base.size
        accent = try c.decodeIfPresent(ShareAccent.self, forKey: .accent) ?? base.accent
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? base.name
        showsCost = try c.decodeIfPresent(Bool.self, forKey: .showsCost) ?? base.showsCost
        showsModels = try c.decodeIfPresent(Bool.self, forKey: .showsModels) ?? base.showsModels
        showsTools = try c.decodeIfPresent(Bool.self, forKey: .showsTools) ?? base.showsTools
        showsProjects = try c.decodeIfPresent(Bool.self, forKey: .showsProjects) ?? base.showsProjects
        showsTrend = try c.decodeIfPresent(Bool.self, forKey: .showsTrend) ?? base.showsTrend
        showsInsight = try c.decodeIfPresent(Bool.self, forKey: .showsInsight) ?? base.showsInsight
        showsMoreStats = try c.decodeIfPresent(Bool.self, forKey: .showsMoreStats) ?? base.showsMoreStats
        showsToolModels = try c.decodeIfPresent(Bool.self, forKey: .showsToolModels) ?? base.showsToolModels
        rankBasis = try c.decodeIfPresent(ShareRankBasis.self, forKey: .rankBasis) ?? base.rankBasis
    }

    var palette: SharePalette { SharePalette(style: style, accent: accent) }
    var displayName: String? {
        let value = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : String(value.prefix(24))
    }

    private static let key = "share.options"
    static func load(from defaults: UserDefaults) -> Self {
        defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(Self.self, from: $0) } ?? Self()
    }
    func save(to defaults: UserDefaults) {
        if let data = try? JSONEncoder().encode(self) { defaults.set(data, forKey: Self.key) }
    }
}
