import AppKit
import SwiftUI
@testable import TokenDogCore
import XCTest
@testable import TokenDog

@MainActor final class LocalizationTests: XCTestCase {
    func testLanguagePreferenceOrderAndLegacySettings() {
        XCTAssertEqual(AppLanguage.resolve(["fr"]), "zh-Hans")
        XCTAssertEqual(AppLanguage.resolve(["fr", "en-US"]), "en")
        XCTAssertEqual(AppLanguage.resolve(["de-DE"]), "de")
        XCTAssertEqual(AppLanguage.resolve(["zh-TW"]), "zh-Hant")
        let suite = "TokenDog.test.language." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set("深色", forKey: "displayAppearance")
        defaults.set("千/万/亿", forKey: "tokenUnits")
        defaults.set("药丸", forKey: "islandShape")
        defaults.set("强制人民币", forKey: "money.mode")
        AppLanguage.migrateSettings(in: defaults)
        AppLanguage.migrateSettings(in: defaults)
        XCTAssertEqual(defaults.string(forKey: "displayAppearance"), DisplayAppearance.dark.rawValue)
        XCTAssertEqual(defaults.string(forKey: "tokenUnits"), TokenUnits.chinese.rawValue)
        XCTAssertEqual(defaults.string(forKey: "islandShape"), IslandShape.pill.rawValue)
        XCTAssertEqual(defaults.string(forKey: "money.mode"), MoneyMode.cny.rawValue)
        AppLanguage.select("de", in: defaults)
        XCTAssertEqual(defaults.persistentDomain(forName: suite)?["AppleLanguages"] as? [String], ["de"])
        AppLanguage.select("system", in: defaults)
        XCTAssertNil(defaults.persistentDomain(forName: suite)?["AppleLanguages"])
    }

    func testBundledCatalogsHaveMatchingKeysAndArgumentTypes() throws {
        for bundle in [Bundle.main, CoreLanguage.bundle] {
            let tables = try AppLanguage.supported.map { code -> [String: [String]] in
                let file = try XCTUnwrap(bundle.url(forResource: "Localizable", withExtension: "strings", subdirectory: nil, localization: code))
                let simple = try XCTUnwrap(PropertyListSerialization.propertyList(from: Data(contentsOf: file), format: nil) as? [String: String])
                var entries = simple.mapValues { [$0] }
                if let file = bundle.url(forResource: "Localizable", withExtension: "stringsdict", subdirectory: nil, localization: code) {
                    let plurals = try XCTUnwrap(PropertyListSerialization.propertyList(from: Data(contentsOf: file), format: nil) as? [String: [String: Any]])
                    for (key, record) in plurals {
                        let forms = try XCTUnwrap(record["value"] as? [String: String])
                        XCTAssertNotNil(forms["other"], key)
                        if ["en", "de"].contains(code) { XCTAssertNotNil(forms["one"], key) }
                        entries[key] = ["one", "other"].compactMap { forms[$0] }
                    }
                }
                return entries
            }
            let source = tables[0]
            XCTAssertGreaterThan(source.count, 12)
            for table in tables.dropFirst() {
                XCTAssertEqual(Set(table.keys), Set(source.keys))
                for (key, forms) in table {
                    for value in forms {
                        XCTAssertFalse(value.isEmpty, key)
                        func placeholders(_ string: String) -> [String] {
                            string.replacingOccurrences(of: "%%", with: "").matches(of: /%(?:[0-9]+\$)?(lld|llu|ld|lu|lf|d|u|f|@)/)
                                .map { String($0.output.1) }.sorted()
                        }
                        XCTAssertEqual(placeholders(key), placeholders(value), key)
                    }
                }
            }
        }
    }

    func testLocalizedDemoScreens() async throws {
        let store = try await workspaceFixture()
        let quotas = QuotaCenter(demoState: .ready)
        let language = AppLanguage.current
        let darkModes = language == "de" ? [false, true] : [false]
        for dark in darkModes {
            let scheme: ColorScheme = dark ? .dark : .light
            var pages: [(String, AnyView, CGSize)] = [
                ("quota", AnyView(QuotaView(center: quotas, service: store.queryService)), CGSize(width: 1060, height: 700)),
                ("sessions", AnyView(SessionsView(store: store)), CGSize(width: 1000, height: 700)),
                ("menu", AnyView(StatusPanel(store: store, quotas: quotas)), CGSize(width: 338, height: 590)),
                ("settings", AnyView(PreferencesWindow(store: store, section: .general)), CGSize(width: 840, height: 590))
            ]
            if language == "en" {
                let size = CGSize(width: 1180, height: 800)
                pages += [
                    ("overview", AnyView(DashboardView(store: store)), size),
                    ("models", AnyView(ModelsView(store: store)), size),
                    ("requests", AnyView(RequestAnalyticsView(store: store)), size)
                ]
            }
            if !dark, ["de", "ja"].contains(language) {
                pages += [
                    ("filters", AnyView(FilterPanel(store: store, query: store.query)), CGSize(width: 460, height: 460)),
                    ("models", AnyView(ModelsView(store: store)), CGSize(width: 1180, height: 720))
                ]
            }
            for (page, view, size) in pages {

                let host = NSHostingView(rootView: view.environment(\.locale, AppLanguage.locale).environment(\.colorScheme, scheme))
                let frame = CGRect(origin: .zero, size: size)
                let window = NSWindow(contentRect: frame, styleMask: [.titled,.resizable], backing: .buffered, defer: false)
                window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                window.contentView = host
                window.setContentSize(size)
                window.orderBack(nil)
                defer { window.orderOut(nil); window.contentView = nil }
                try await Task.sleep(for: .milliseconds(260))
                host.layoutSubtreeIfNeeded()
                if language == "en" {
                    // Vision sometimes reads an em dash as 一 or a square icon as 口.
                    // Only clean those shapes in OCR results; accessibility strings remain exact.
                    let scanned = try visibleLabels(in: host).map(\.0).filter { $0 != "口" }.map {
                        $0.replacingOccurrences(of: #"(?<=[/・·•])\s*一$"#, with: "—", options: .regularExpression)
                    }
                    let labels = Self.accessibleLabels(in: window).union(scanned)
                    XCTAssertGreaterThan(labels.count, 2, page)
                    for label in labels where label.range(of: #"\p{Unified_Ideograph}"#, options: .regularExpression) != nil {
                        // Language autonyms and model names supplied by the synthetic fixture are intentional.
                        let allowed = ["简体中文", "繁體中文", "日本語", "实验模型"]
                        XCTAssertTrue(allowed.contains { label.contains($0) }, "\(page): \(label)")
                    }
                }
                let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                host.cacheDisplay(in: host.bounds, to: bitmap)
                let image = NSImage(size: host.bounds.size)
                image.addRepresentation(bitmap)
                let attachment = XCTAttachment(image: image)
                attachment.name = "r5-\(language)-\(dark ? "dark" : "light")-\(page)"
                attachment.lifetime = .keepAlways
                add(attachment)
            }
        }
    }
    func testBankedResetsVisibleOnQuotaPageAndMenuWithoutTrackedWindows() async throws {
        let now = Date.now
        let end = Int(Calendar.current.startOfDay(for: now).timeIntervalSince1970) + 36 * 3600
        let credits: [[String: Any]] = (0..<4).reversed().map {
            ["id": "fixture-\($0)", "status": "available", "resetType": "codexRateLimits", "expiresAt": end + $0 * 3600]
        }
        let data = try JSONSerialization.data(withJSONObject: ["result": [
            "rateLimits": ["primary": NSNull()], "rateLimitResetCredits": ["availableCount": 5, "credits": credits]
        ]])
        let center = QuotaCenter(demoState: .empty)
        center.acceptCodex(try CodexLiveQuota.decode(data, observedAt: now))
        let store = try await workspaceFixture()
        center.setTrackedMenuQuotas([])
        let countText = String(localized: "剩余 \(5) 次")
        let pages: [(AnyView, CGSize)] = [
            (AnyView(StatusPanel(store: store, quotas: center)), CGSize(width: 332, height: 560)),
            (AnyView(QuotaView(center: center)), CGSize(width: 1050, height: 750))
        ]
        for (page, size) in pages {
            let host = NSHostingView(rootView: page.environment(\.locale, AppLanguage.locale))
            let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.titled], backing: .buffered, defer: false)
            window.contentView = host
            window.orderBack(nil)
            defer { window.orderOut(nil); window.contentView = nil }
            try await Task.sleep(for: .milliseconds(250))
            let labels = try visibleLabels(in: host).map(\.0).joined().filter { !$0.isWhitespace }
            XCTAssertTrue(labels.contains("CodexBankedReset"), labels)
            XCTAssertTrue(labels.contains(countText.filter { !$0.isWhitespace }), labels)
            for index in 0..<4 {
                let date = Date(timeIntervalSince1970: TimeInterval(end + index * 3600))
                let stamp = Calendar.current.isDate(now, equalTo: date, toGranularity: .year) ? QuotaClock.time(date) : windowDate(date)
                XCTAssertEqual(labels.contains(stamp.filter { !$0.isWhitespace }), index < 3, labels)
            }
        }
        center.setVisible(false, provider: "codex", line: QuotaCenter.bankedResetKey)
        XCTAssertNil(center.visibleBankedResets)
        center.setVisible(true, provider: "codex", line: QuotaCenter.bankedResetKey)
        center.rejectDesktop("codex", error: CodexRPCFailure.notLoggedIn)
        XCTAssertNil(center.visibleBankedResets)
    }

    private static func accessibleLabels(in window: NSWindow) -> Set<String> {
        NSAccessibility.post(element: window, notification: .layoutChanged)
        let root = window.contentView!
        var pending: [Any] = [root, window], visited = Set<ObjectIdentifier>(), result = Set<String>()
        while let object = pending.popLast() as? NSObject {
            guard visited.insert(ObjectIdentifier(object)).inserted else { continue }
            for attribute in ["accessibilityLabel", "accessibilityTitle", "accessibilityValue", "accessibilityHelp"] {
                let selector = NSSelectorFromString(attribute)
                if object.responds(to: selector), let text = object.perform(selector)?.takeUnretainedValue() as? String, !text.isEmpty {
                    result.insert(text)
                }
            }
            if let view = object as? NSView { pending.append(contentsOf: view.subviews) }
            for attribute in ["accessibilityChildren", "accessibilityChildrenInNavigationOrder", "accessibilityVisibleChildren", "accessibilityContents"] {
                let children = NSSelectorFromString(attribute)
                if object.responds(to: children), let items = object.perform(children)?.takeUnretainedValue() as? [Any] {
                    pending.append(contentsOf: items)
                }
            }
        }
        return result
    }
}
