import Foundation
import XCTest
import TokenDogCore

@testable import TokenDog

final class MenuBarConfigurationTests: XCTestCase {
    func testMigratesOldNumberPreferenceWithoutEnablingMenu() throws {
        let suite = "TokenDog.MenuBarPreferencesTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let initial = MenuBarConfiguration()

        XCTAssertEqual(MenuBarConfiguration.load(from: defaults), initial)
        defaults.removePersistentDomain(forName: suite)
        defaults.set(false, forKey: "menuShowsTokens")
        XCTAssertEqual(MenuBarConfiguration.load(from: defaults), .init(first: nil))
        defaults.set(true, forKey: "menuShowsTokens")
        XCTAssertEqual(MenuBarConfiguration.load(from: defaults), .init(first: nil), "完成迁移后继续使用新配置")
        defaults.removePersistentDomain(forName: suite)
        defaults.set(true, forKey: "menuShowsTokens")
        XCTAssertEqual(MenuBarConfiguration.load(from: defaults), initial)

        let window = MenuQuotaID(provider: "codex", scope: "demo", kind: .window, key: ["primary", "300"])
        let chosen = MenuBarConfiguration(icon: .tool(.codex), stacked: true,
                                          first: .reset(window), second: .dollars(.week, .codex))
        chosen.save(to: defaults)
        defaults.set(false, forKey: "menuShowsTokens")
        XCTAssertEqual(MenuBarConfiguration.load(from: defaults), chosen)
        XCTAssertNil(defaults.object(forKey: "menuBarEnabled"))
    }

    func testDevinSourcesAppearAsOneToolAndLegacySelectionsAreMerged() throws {
        XCTAssertEqual(SourceKind.tools.filter { $0.label == "Devin" }, [.devinCLI])
        XCTAssertEqual(SourceKind.devinCLI.toolSources.map(\.sourceLabel), ["Devin CLI", "Devin Desktop"])
        let suite = "TokenDog.DevinPreferencesTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let menu = MenuBarConfiguration(icon: .tool(.devinDesktop), first: .tokens(.today, .devinCLI), second: .dollars(.week, .devinDesktop))
        defaults.set(try JSONEncoder().encode(menu), forKey: "menuBar.configuration.v1")
        let loaded = MenuBarConfiguration.load(from: defaults)
        XCTAssertEqual(loaded.icon, .tool(.devinCLI))
        XCTAssertEqual(loaded.metrics, [.tokens(.today, .devinCLI), .dollars(.week, .devinCLI)])
        let island = IslandConfiguration(left: .speed(.devinDesktop), right: .speed(.devinCLI))
        defaults.set(try JSONEncoder().encode(island), forKey: "island.configuration.v1")
        XCTAssertEqual(IslandConfiguration.load(from: defaults).metrics, [.speed(.devinCLI)])
    }

    func testToolIconRequiresOneCommonExplicitSource() {
        let config = MenuBarConfiguration(icon: .tool(.codex), first: .speed(.codex),
                                          second: .tokens(.week, .codex))
        XCTAssertEqual(config.commonTool, .codex)
        XCTAssertEqual(config.normalized(), config)

        for mismatched: MenuMetricChoice in [.tokens(.week, nil), .dollars(.today, .cursor), .speed(nil)] {
            var mixed = config
            mixed.second = mismatched
            XCTAssertNil(mixed.commonTool)
            XCTAssertEqual(mixed.normalized().icon, .dog)
            XCTAssertEqual(mixed.normalized().metrics, [.speed(.codex), mismatched])
        }
        let cursor = MenuBarConfiguration(icon: .tool(.codex), first: nil, second: .speed(.cursor))
        XCTAssertEqual(cursor.commonTool, .cursor)
        XCTAssertEqual(cursor.normalized().icon, .dog)
    }

    func testEmptyConfigurationStillHasAnEntryAndMetricsCanStandAlone() {
        for icon in [MenuIconChoice.hidden, .tool(.codex)] {
            XCTAssertEqual(MenuBarConfiguration(icon: icon, first: nil).normalized().icon, .dog)
        }
        let onlyPaw = MenuBarConfiguration(icon: .paw, first: nil)
        XCTAssertEqual(onlyPaw.normalized(), onlyPaw)
        let onlySecond = MenuBarConfiguration(icon: .hidden, first: nil, second: .dollars(.week, nil))
        XCTAssertEqual(onlySecond.normalized(), onlySecond)
    }
}
