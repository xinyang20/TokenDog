import Foundation
import TokenDogCore

enum MenuPeriod: String, Codable, CaseIterable {
    case today, week

    var title: String { self == .today ? String(localized: "今日") : String(localized: "近 7 天") }

    func interval(at date: Date, calendar: Calendar) -> DateInterval? {
        var filter = UsageFilter()
        filter.preset = self == .today ? .today : .week
        return filter.interval(now: date, calendar: calendar)
    }
}

enum MenuIconChoice: Codable, Hashable {
    case dog, paw, tool(SourceKind), hidden
}

enum MenuMetricChoice: Codable, Hashable {
    case tokens(MenuPeriod, SourceKind?)
    case dollars(MenuPeriod, SourceKind?)
    case speed(SourceKind?)
    case percent(MenuQuotaID)
    case reset(MenuQuotaID)
    case balance(MenuQuotaID)

    var forDisplayTool: Self {
        switch self {
        case let .tokens(period, source): .tokens(period, source?.tool)
        case let .dollars(period, source): .dollars(period, source?.tool)
        case let .speed(source): .speed(source?.tool)
        default: self
        }
    }

    var tool: SourceKind? {
        switch self {
        case .tokens(_, let tool), .dollars(_, let tool), .speed(let tool): tool
        case .percent(let id), .reset(let id), .balance(let id): id.tool
        }
    }
}

struct MenuBarConfiguration: Codable, Equatable {
    var icon: MenuIconChoice = .dog
    var stacked = false
    var first: MenuMetricChoice? = .tokens(.today, nil)
    var second: MenuMetricChoice?

    var metrics: [MenuMetricChoice] { [first, second].compactMap { $0 } }

    var commonTool: SourceKind? {
        guard let tool = metrics.first?.tool,
              metrics.allSatisfy({ $0.tool == tool }) else { return nil }
        return tool
    }

    func normalized() -> Self {
        var result = self
        result.first = first?.forDisplayTool
        result.second = second?.forDisplayTool
        if first != second && result.first == result.second { result.second = nil }
        if case .tool(let source) = icon { result.icon = .tool(source.tool) }
        switch result.icon {
        case .tool(let tool) where result.commonTool != tool:
            result.icon = .dog
        case .hidden where result.metrics.isEmpty:
            result.icon = .dog
        default:
            break
        }
        return result
    }

    private static let key = "menuBar.configuration.v1"

    static func load(from defaults: UserDefaults) -> Self {
        if let data = defaults.data(forKey: key),
           let stored = try? JSONDecoder().decode(Self.self, from: data) {
            return stored.normalized()
        }
        let showsTokens = defaults.object(forKey: "menuShowsTokens") as? Bool ?? true
        let migrated = Self(first: showsTokens ? .tokens(.today, nil) : nil)
        if defaults.object(forKey: key) == nil { migrated.save(to: defaults) }
        return migrated
    }

    func save(to defaults: UserDefaults) {
        if let data = try? JSONEncoder().encode(normalized()) {
            defaults.set(data, forKey: Self.key)
        }
    }
}

struct IslandConfiguration: Codable, Equatable {
    var left: MenuMetricChoice? = .tokens(.today, nil)
    var right: MenuMetricChoice? = .dollars(.today, nil)

    var metrics: [MenuMetricChoice] { [left, right].compactMap { $0 } }

    func normalized() -> Self {
        let first = left?.forDisplayTool
        let second = right?.forDisplayTool
        return Self(left: first, right: left != right && first == second ? nil : second)
    }

    private static let key = "island.configuration.v1"
    private static let legacyKeys = ["islandLeftMetric", "islandRightMetric"]

    static func load(from defaults: UserDefaults, quota: () -> MenuQuotaID? = { nil }) -> Self {
        if let data = defaults.data(forKey: key),
           let stored = try? JSONDecoder().decode(Self.self, from: data) {
            return stored.normalized()
        }
        let fallback = Self()
        func legacy(_ name: String, _ standard: MenuMetricChoice?) -> MenuMetricChoice? {
            switch defaults.string(forKey: name) {
            case "today": .tokens(.today, nil)
            case "cost": .dollars(.today, nil)
            case "speed": .speed(nil)
            case "quota": quota().map(MenuMetricChoice.percent) ?? .tokens(.today, nil)
            default: standard
            }
        }
        let migrated = Self(left: legacy(legacyKeys[0], fallback.left), right: legacy(legacyKeys[1], fallback.right))
        if legacyKeys.contains(where: { defaults.object(forKey: $0) != nil }) { migrated.save(to: defaults) }
        return migrated
    }

    func save(to defaults: UserDefaults) {
        if let data = try? JSONEncoder().encode(normalized()) {
            defaults.set(data, forKey: Self.key)
        }
    }
}
