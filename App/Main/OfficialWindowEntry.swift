import SwiftUI
import TokenDogCore

struct VisibleWindowDraft {
    var plan = SubscriptionPlan.openCodeGo
    var pool = SubscriptionPool.plan
    var cycle = SubscriptionCycle.weekly
    var label = ""
    var observed = Date.now
    var start: Date?
    var end: Date?
    var percent = ""
    var cap = ""
    var used = ""
    var remaining = ""
    var unit = ""

    struct FieldIssue: Error { let guidance: String }
    static func pools(for plan: SubscriptionPlan) -> [SubscriptionPool] {
        switch plan {
        case .factory: [.factoryStandard, .factoryCore, .factoryPremium]
        case .cursorLegacy: [.cursorModels, .otherModels, .grokBot]
        case .xSubscription: [.shared]
        default: [.plan]
        }
    }

    func sample(now: Date = .now) throws -> SubscriptionWindowSample {
        guard Self.pools(for: plan).contains(pool), plan != .deepSeekAPI else {
            throw FieldIssue(guidance: String(localized: "请选择当前订阅提供的额度池。"))
        }
        guard observed <= now, start.map({ $0 <= observed }) ?? true, end.map({ observed < $0 }) ?? true else {
            throw FieldIssue(guidance: String(localized: "观测时间必须在这个窗口内，且不能晚于当前时间。"))
        }
        let title = label.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...80).contains(title.count) else {
            throw FieldIssue(guidance: String(localized: "填写页面显示的窗口名，最多 80 个字符。后续观测请使用同一名称。"))
        }
        func number(_ text: String) throws -> Double? {
            let s = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !s.isEmpty else { return nil }
            guard let n = Double(s), n.isFinite, n >= 0 else { throw FieldIssue(guidance: String(localized: "额度字段只能填非负数字。未知项留空。")) }
            return n
        }
        let p = try number(percent), maximum = try number(cap), spent = try number(used), left = try number(remaining)
        guard [p, maximum, spent, left].contains(where: { $0 != nil }), (p ?? 0) <= 100 else {
            throw FieldIssue(guidance: String(localized: "至少填写一个额度数值。已用百分比的范围是 0–100。"))
        }
        let nativeUnit = unit.trimmingCharacters(in: .whitespacesAndNewlines)
        if maximum != nil || spent != nil || left != nil {
            guard (1...30).contains(nativeUnit.count), !["%", "％"].contains(nativeUnit) else {
                throw FieldIssue(guidance: String(localized: "请填写原始单位，例如请求、USD 或 credits。百分比填在单独的已用比例栏。"))
            }
        }
        if let maximum {
            let tolerance = max(0.00000001, maximum * 0.0000001)
            guard (spent ?? 0) <= maximum + tolerance, (left ?? 0) <= maximum + tolerance else {
                throw FieldIssue(guidance: String(localized: "已用量和剩余额度都应在上限以内，并采用相同单位。"))
            }
            if let spent, let left, abs(spent + left - maximum) > tolerance {
                throw FieldIssue(guidance: String(localized: "已用量与剩余额度之和与上限不符。请核对是否来自同一个池。"))
            }
        }
        if let p, let total = maximum ?? spent.flatMap({ s in left.map { s + $0 } }), total > 0,
           let consumption = spent ?? left.map({ total - $0 }), abs(p - 100 * consumption / total) > 1 {
            throw FieldIssue(guidance: String(localized: "已用比例与同单位的用量相差超过一个百分点。请核对官网数值或将未知项留空。"))
        }
        let rollingMinutes: [SubscriptionCycle: Int] = [.fiveHours: 300, .weekly: 10_080, .monthly: 43_200]
        let series = plan == .factory ? pool.rawValue + "/" + cycle.rawValue : pool.rawValue
        return SubscriptionWindowSample(plan: plan, pool: pool, scope: "",
            windowKey: "manual/" + series + "/" + title, label: title, cycle: cycle,
            observedAt: observed, startsAt: start, resetsAt: end, durationMinutes: plan == .factory ? rollingMinutes[cycle] : nil, percentUsed: p,
            cap: maximum, used: spent, remaining: left, unit: nativeUnit.isEmpty ? nil : nativeUnit, origin: .manual)
    }
}

struct OfficialWindowEntry: View {
    @ObservedObject var center: QuotaCenter
    @Environment(\.dismiss) private var dismiss
    @State private var draft = VisibleWindowDraft()
    @State private var issue: String?
    @State private var saving = false
    @State private var newAccount = false
    var body: some View {
        SheetScaffold(title: String(localized: "录入官方窗口"), subtitle: String(localized: "按账户页面或官方导出的同一次观测填写。未知项留空。")) {
            ScrollView {
                VStack(alignment: .leading, spacing: Theme.spacing) {
                    SettingsGroup {
                        SettingsRow(String(localized: "订阅")) {
                            ThemedPicker("订阅", selection: $draft.plan, values: SubscriptionPlan.allCases.filter { $0 != .deepSeekAPI }) { $0.windowTitle }.labelsHidden()
                        }
                        SettingsRow(String(localized: "额度池")) {
                            ThemedPicker("额度池", selection: $draft.pool, values: VisibleWindowDraft.pools(for: draft.plan)) { poolLabel($0) }.labelsHidden()
                        }
                        SettingsToggle(String(localized: "从本次起单独记录另一个账户"), isOn: $newAccount)
                        SettingsRow(String(localized: "账期")) {
                            ThemedPicker("账期", selection: $draft.cycle, values: SubscriptionCycle.allCases) { $0.windowTitle }.labelsHidden()
                        }
                        field(String(localized: "官网窗口名称"), text: $draft.label, prompt: String(localized: "例如每周额度或指定模型额度"), width: 230)
                        SettingsRow(String(localized: "观测时间")) {
                            CalendarField(String(localized: "观测时间"), selection: $draft.observed, latest: .now, showsLabel: false)
                        }
                        boundary(String(localized: "已知起始时间"), selection: $draft.start, initial: draft.observed.addingTimeInterval(-3600))
                        boundary(String(localized: "已知重置时间"), selection: $draft.end, initial: draft.observed.addingTimeInterval(3600))
                    }
                    SettingsGroup {
                        field(String(localized: "已用比例（%）"), text: $draft.percent)
                        field(String(localized: "原始单位"), text: $draft.unit, prompt: String(localized: "如 USD、credits、请求"))
                        field(String(localized: "上限"), text: $draft.cap)
                        field(String(localized: "已用量"), text: $draft.used)
                        field(String(localized: "剩余额度"), text: $draft.remaining)
                    }
                }
            }
            if let issue { Text(issue).font(Theme.label).foregroundStyle(Theme.danger) }
        } actions: {
            Text("历史会标注「用户录入」。").font(Theme.small).foregroundStyle(Theme.muted)
            Spacer()
            Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
            Button(saving ? String(localized: "正在保存…") : String(localized: "保存观测")) { Task { await save() } }.buttonStyle(DashboardButton(prominent: true))
        }
        .frame(width: 500, height: 630)
        .disabled(saving).interactiveDismissDisabled(saving)
        .onChange(of: draft.plan) { _, p in draft.pool = VisibleWindowDraft.pools(for: p)[0]; issue = nil }
    }

    init(center: QuotaCenter, plan: SubscriptionPlan? = nil) {
        self.center = center
        if let plan {
            var value = VisibleWindowDraft()
            value.plan = plan
            value.pool = VisibleWindowDraft.pools(for: plan)[0]
            _draft = State(initialValue: value)
        }
    }

    private func field(_ name: String, text: Binding<String>, prompt: String = "", width: CGFloat = 170) -> some View {
        SettingsRow(name) {
            TextField(name, text: text, prompt: Text(prompt)).labelsHidden().themedField().frame(width: width)
        }
    }
    private func boundary(_ name: String, selection: Binding<Date?>, initial: Date) -> some View {
        SettingsRow(name) {
            if selection.wrappedValue != nil {
                CalendarField(name, selection: Binding(get: { selection.wrappedValue ?? initial }, set: { selection.wrappedValue = $0 }), showsLabel: false)
            }
            Toggle(name, isOn: Binding(get: { selection.wrappedValue != nil },
                set: { selection.wrappedValue = $0 ? initial : nil })).toggleStyle(ThemedSwitchStyle())
        }
    }
    private func poolLabel(_ pool: SubscriptionPool) -> String {
        switch pool {
        case .plan: String(localized: "套餐额度")
        case .cursorModels: "Cursor Models"
        case .otherModels: "Other Models"
        case .grokBot: "Grok Bot"
        case .shared: String(localized: "共享周池")
        case .factoryStandard: "Standard"
        case .factoryCore: "Droid Core"
        case .factoryPremium: "Premium"
        case .agyGemini: "Gemini"
        case .agyOther: "Other"
        case .agyArgon: "Argon"
        case .prepaid: String(localized: "预付余额")
        }
    }
    private func save() async {
        guard !saving else { return }
        saving = true
        defer { saving = false }
        do { try await center.keepVisibleWindow(draft.sample(), newScope: newAccount); dismiss() }
        catch let e as VisibleWindowDraft.FieldIssue { issue = e.guidance }
        catch { issue = String(localized: "无法保存本次观测。请检查本地账本可写并重新尝试。") }
    }
}
