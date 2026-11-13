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
        switch icon {
        case .tool(let tool) where commonTool != tool:
            result.icon = .dog
        case .hidden where metrics.isEmpty:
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
