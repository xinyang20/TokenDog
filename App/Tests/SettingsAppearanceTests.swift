import AppKit
import SwiftUI
import TokenDogCore
import XCTest
@testable import TokenDog

@MainActor final class SettingsAppearanceTests: XCTestCase {
    private static let snapshots: URL = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().appending(path: "build/verification/settings")

    private func capture<V: View>(_ view: V, name: String, size: CGSize, dark: Bool,
                                  inspect: (NSView, NSWindow) async throws -> Void = { _, _ in }) async throws {
        let host = NSHostingView(rootView: view.environment(\.locale, AppLanguage.locale).environment(\.colorScheme, dark ? .dark : .light))
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.contentView = host
        window.setContentSize(size)
        window.orderBack(nil)
        defer { window.orderOut(nil); window.contentView = nil }
        try await Task.sleep(for: .milliseconds(300))
        host.layoutSubtreeIfNeeded()
        let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        try FileManager.default.createDirectory(at: Self.snapshots, withIntermediateDirectories: true)
        try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: Self.snapshots.appending(path: name + ".png"))
        try await inspect(host, window)
    }

    func testEverySectionAndSheetRendersInThemePacks() async throws {
        let previousPaths = DemoMode.defaults.object(forKey: "sourcePaths")
        let paths = Dictionary(uniqueKeysWithValues: SourceKind.allCases.map { ($0.rawValue, "/Demo/sources/" + $0.rawValue) })
        DemoMode.defaults.set(paths, forKey: "sourcePaths")
        let previousRates = DemoMode.defaults.object(forKey: "prices.showsRates")
        defer {
            DemoMode.defaults.set(previousPaths, forKey: "sourcePaths")
            DemoMode.defaults.set(previousRates, forKey: "prices.showsRates")
        }
        let store = try await workspaceFixture()
        let quotas = QuotaCenter(demoState: .ready)
        let appearance = AppearanceSettings.shared
        let previousPack = appearance.pack, previousMode = appearance.mode
        let islandWasEnabled = store.islandEnabled
        defer { appearance.pack = previousPack; appearance.mode = previousMode; store.islandEnabled = islandWasEnabled }
        store.islandEnabled = true
        let readable = ["zh-Hans", "en"].contains(AppLanguage.current)
        for (pack, dark) in [(ThemePack.standard, false), (.absolutely, false), (.broadsheet, false), (.terminal, true), (.neon, true)] {
            appearance.pack = pack
            appearance.mode = dark ? .dark : .light
            let mode = (AppLanguage.current == "zh-Hans" ? "" : AppLanguage.current + "-") + pack.rawValue + (dark ? "-dark-" : "-light-")
            for section in PreferencesWindow.SettingSection.allCases {
                DemoMode.defaults.set(pack == .standard, forKey: "prices.showsRates")
                try await capture(PreferencesWindow(store: store, section: section), name: mode + section.rawValue,
                                  size: CGSize(width: 840, height: 1100), dark: dark) { host, _ in
                    guard readable, pack == .standard else { return }
                    let labels = try self.visibleLabels(in: host).map(\.0).joined().filter { !$0.isWhitespace }
                    XCTAssertTrue(labels.contains(section.title.filter { !$0.isWhitespace }), "\(section.rawValue)：\(labels)")
                }
            }
            try await capture(QuotaConnectionSheet(provider: .devin, center: quotas), name: mode + "sheet-connection",
                              size: CGSize(width: 510, height: 420), dark: dark)
            try await capture(PriceUpdateView(targets: { [] }) {}, name: mode + "sheet-prices", size: CGSize(width: 540, height: 380), dark: dark)
            try await capture(OfficialWindowEntry(center: quotas, plan: .factory), name: mode + "sheet-window",
                              size: CGSize(width: 500, height: 630), dark: dark)
            try await capture(CursorReview(store: store), name: mode + "sheet-cursor", size: CGSize(width: 720, height: 450), dark: dark)
            try await capture(CodexAuditSheet(database: URL(fileURLWithPath: "/Demo/state_5.sqlite"), service: XCTUnwrap(store.queryService)),
                              name: mode + "sheet-codex", size: CGSize(width: 680, height: 460), dark: dark)
        }
    }

    func testAntigravityDataSourceActionSharesItsConnectionRow() async throws {
        let store = try await workspaceFixture()
        let suite = "TokenDog.test.connections." + UUID().uuidString
        let prefs = try XCTUnwrap(UserDefaults(suiteName: suite))
        let folder = FileManager.default.temporaryDirectory.appending(path: suite)
        defer { prefs.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: folder) }
        let center = QuotaCenter(historyDirectory: folder, visibilityDefaults: prefs, accountDefaults: prefs)
        let view = VStack(alignment: .leading, spacing: Theme.spacing) {
            QuotaConnections(center: center, store: store)
        }.padding(Theme.pagePadding).background(Theme.background).buttonStyle(DashboardButton())
        try await capture(view, name: "antigravity-connection", size: CGSize(width: 650, height: 1100), dark: false) { host, _ in
            let row = try XCTUnwrap(self.visibleLabelPoint("Antigravity", in: host))
            let action = try XCTUnwrap(self.visibleLabelPoint("数据来源", in: host))
            XCTAssertGreaterThan(action.x, row.x)
            XCTAssertLessThan(abs(action.y - row.y), 15)
        }
    }

    func testSwitchTogglesOnlyFromTheControl() async throws {
        final class Box: ObservableObject { @Published var value = false }
        struct Harness: View {
            @ObservedObject var box: Box
            var body: some View {
                SettingsGroup { SettingsToggle("Alpha", isOn: $box.value) }
                    .padding(Theme.pagePadding).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top).background(Theme.background)
            }
        }
        let box = Box()
        try await capture(Harness(box: box), name: "switch", size: CGSize(width: 420, height: 120), dark: false) { host, window in
            let label = try XCTUnwrap(self.visibleLabelPoint("Alpha", in: host))
            try self.click(label, in: window)
            try await Task.sleep(for: .milliseconds(250))
            XCTAssertFalse(box.value, "点标题不应切换开关")
            let edge = host.bounds.maxX - Theme.pagePadding - SettingsMetrics.rowInset
            for expected in [true, false] {
                try self.click(CGPoint(x: edge - SettingsMetrics.switchSize.width / 2, y: label.y), in: window)
                try await Task.sleep(for: .milliseconds(250))
                XCTAssertEqual(box.value, expected)
            }
        }
    }
}
