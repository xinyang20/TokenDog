import AppKit
import SwiftUI
import TokenDogCore

enum AppLanguage {
    static let supported = ["zh-Hans", "en", "zh-Hant", "ja", "ko", "de"]
    static let names = ["zh-Hans": "简体中文", "en": "English", "zh-Hant": "繁體中文", "ja": "日本語", "ko": "한국어", "de": "Deutsch"]

    static func resolve(_ preferences: [String]) -> String {
        for identifier in preferences {
            let language = Locale.Language(identifier: identifier)
            guard let code = language.languageCode?.identifier else { continue }
            if code == "zh" { return language.maximalIdentifier.contains("Hant") ? "zh-Hant" : "zh-Hans" }
            if supported.contains(code) { return code }
        }
        return "zh-Hans"
    }

    static let current = resolve(UserDefaults.standard.stringArray(forKey: "AppleLanguages") ?? Locale.preferredLanguages)
    static let locale = Locale(identifier: current)
    static var calendar: Calendar {
        var calendar = Calendar.current
        let first = calendar.firstWeekday
        calendar.locale = locale
        calendar.firstWeekday = first
        return calendar
    }

    static func selected(in defaults: UserDefaults) -> String {
        defaults.string(forKey: "language.selection") ?? "system"
    }

    static func select(_ value: String, in defaults: UserDefaults) {
        if supported.contains(value) {
            defaults.set(value, forKey: "language.selection")
            defaults.set([value], forKey: "AppleLanguages")
        } else {
            defaults.removeObject(forKey: "language.selection")
            defaults.removeObject(forKey: "AppleLanguages")
        }
    }

    static func compare(_ a: String, _ b: String) -> ComparisonResult {
        switch current {
        case "zh-Hans": a.compare(b, options: [.caseInsensitive, .numeric], locale: Locale(identifier: "zh_CN@collation=pinyin"))
        case "zh-Hant": a.compare(b, options: [.caseInsensitive, .numeric], locale: locale)
        default: a.localizedStandardCompare(b)
        }
    }

    static func migrateSettings(in defaults: UserDefaults) {
        let mappings = [
            "islandShape": ["自动":"automatic", "刘海":"notch", "药丸":"pill"],
            "islandLeftMetric": ["今日 token":"today", "API 估值":"cost", "最近速度":"speed", "订阅额度":"quota"],
            "islandRightMetric": ["今日 token":"today", "API 估值":"cost", "最近速度":"speed", "订阅额度":"quota"],
            "themePack": ["默认":"standard", "Absolutely":"absolutely"],
            "displayAppearance": ["浅色":"light", "深色":"dark", "跟随系统":"system"],
            "selectorGlassMode": ["跟随系统":"system", "应用内设置":"custom", "关闭":"off"],
            "tokenUnits": ["K/M/B":"international", "千/万/亿":"chinese"],
            "filter.choiceOrder": ["最近使用":"recent", "拼音 A–Z":"name"],
            "money.mode": ["默认":"automatic", "强制美元":"usd", "强制人民币":"cny"]
        ]
        for (key, map) in mappings {
            if let old = defaults.string(forKey: key), let code = map[old] { defaults.set(code, forKey: key) }
        }
    }
}

struct LanguagePreference: View {
    @State private var selection = AppLanguage.selected(in: DemoMode.defaults)
    @State private var initial = AppLanguage.selected(in: DemoMode.defaults)
    @State private var error: String?
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Picker("语言", selection: $selection) {
                Text("跟随系统").tag("system")
                ForEach(AppLanguage.supported, id: \.self) { id in Text(verbatim: AppLanguage.names[id] ?? id).tag(id) }
            }
            .onChange(of: selection) { _, value in AppLanguage.select(value, in: DemoMode.defaults) }
            if selection != initial {
                HStack {
                    Text("重启后生效")
                    Button("立即重启") {
                        let configuration = NSWorkspace.OpenConfiguration()
                        configuration.createsNewApplicationInstance = true
                        NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: configuration) { app, failure in
                            Task { @MainActor in
                                if app != nil { NSApp.terminate(nil) }
                                else { error = failure?.localizedDescription }
                            }
                        }
                    }
                }
            }
            if let error { Text(error).foregroundStyle(Theme.warning) }
        }
    }
}

/// Format previously archived quota labels at presentation time. Keep source keys intact.
enum QuotaLabel {
    static func display(_ raw: String) -> String {
        raw.components(separatedBy: " · ").map { component in
            let words = component.split(separator: " ")
            if words.count == 2, let count = Int(words[0]) {
                switch words[1] {
                case "天": return String(localized: "\(count) 天")
                case "小时": return String(localized: "\(count) 小时")
                case "分钟": return String(localized: "\(count) 分钟")
                default: break
                }
            }
            return Bundle.main.localizedString(forKey: component, value: component, table: nil)
        }.joined(separator: " · ")
    }
}
