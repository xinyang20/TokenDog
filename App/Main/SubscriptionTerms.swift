import SwiftUI
import TokenDogCore

enum SubscriptionTermSettings {
    static let enabledKey = "quota.subscriptionTerms.enabled"
    /// Cards whose local usage can be matched to a subscription. DeepSeek bills per request.
    static let cards: Set<String> = ["codex", "claude", "cursor", "devin", "factory", "go", "glmCN", "glmGlobal", "antigravity"]
    static let candidatePlans: Set<SubscriptionPlan> = [.chatGPT, .devin, .cursorLegacy, .xSubscription, .factory, .claude]
}

extension SubscriptionTerm {
    static func demo(now: Date) -> [SubscriptionTerm] {
        let today = CalendarDay(now)
        func started(_ daysLeft: Int) -> CalendarDay {
            let renewal = CalendarDay(Calendar.current.date(byAdding: .day, value: daysLeft, to: now) ?? now)
            return renewal.addingMonths(-1, anchorDay: renewal.day)
        }
        func price(_ start: CalendarDay, _ amount: Decimal, _ currency: String) -> [SubscriptionPrice] {
            [SubscriptionPrice(effective: start, amount: amount, currency: currency)]
        }
        let go = started(5), cursor = started(2), glm = today.addingMonths(-2, anchorDay: today.day)
        return [
            SubscriptionTerm(binding: .init(card: "go"), planName: "Go", start: go, prices: price(go, 10, "USD")),
            SubscriptionTerm(binding: .init(card: "cursor"), planName: "The X Subscription", start: cursor, prices: price(cursor, 20, "USD")),
            SubscriptionTerm(binding: .init(card: "glmCN"), planName: "Coding Plan", interval: .quarter,
                             start: glm, prices: price(glm, 120, "CNY")),
        ]
    }
}

extension ExpiryReminder {
    @MainActor var color: Color? {
        switch self {
        case .none: nil
        case .soon: Theme.warning
        case .urgent: Theme.danger
        }
    }
}

extension QuotaCenter {
    func windowPlan(for key: String) -> SubscriptionPlan? {
        if let plan = displayedSnapshot(key)?.windowSamples?.first?.plan { return plan }
        switch key {
        case "codex": return .chatGPT
        case "antigravity": return .googleAI
        case "claude": return .claude
        case "cursor": return displayedSnapshot(key)?.plan == "The X Subscription" ? .xSubscription : .cursorLegacy
        case "go": return .openCodeGo
        case "factory": return .factory
        case "devin": return .devin
        case "glmCN": return .glmDomestic
        case "glmGlobal": return .glmInternational
        default: return nil
        }
    }

    /// Antigravity's model groups do not overlap, so their amounts can be added for one Google AI plan.
    func subscriptionPools(for key: String) -> [SubscriptionPool] {
        key == "antigravity" ? [.agyGemini, .agyOther, .agyArgon] : [.plan]
    }

    func billingHint(for key: String) -> QuotaBillingHint? {
        let snapshot = displayedSnapshot(key)
        var hint = snapshot?.billing ?? QuotaBillingHint()
        if hint.planName == nil, let plan = snapshot?.plan?.trimmingCharacters(in: .whitespacesAndNewlines), !plan.isEmpty {
            hint.planName = String(localized: String.LocalizationValue(plan))
        }
        return hint.isEmpty ? nil : hint
    }
}

enum SubscriptionTermText {
    static func day(_ day: CalendarDay) -> String {
        day.start().formatted(.dateTime.locale(AppLanguage.locale).year().month(.twoDigits).day(.twoDigits))
    }

    static func cycle(_ interval: BillingInterval, _ count: Int) -> String {
        switch (interval, count) {
        case (.month, 1): String(localized: "每月")
        case (.quarter, 1): String(localized: "每季度")
        case (.year, 1): String(localized: "每年")
        case (.month, _): String(localized: "每 \(count) 个月")
        case (.quarter, _): String(localized: "每 \(count) 个季度")
        case (.year, _): String(localized: "每 \(count) 年")
        }
    }

    static func unit(_ interval: BillingInterval) -> String {
        switch interval {
        case .month: String(localized: "月")
        case .quarter: String(localized: "季度")
        case .year: String(localized: "年")
        }
    }

    static func basis(_ basis: BillingBasis, _ interval: BillingInterval) -> String {
        switch (basis, interval) {
        case (.calendar, .month): String(localized: "自然月")
        case (.calendar, .quarter): String(localized: "自然季度")
        case (.calendar, .year): String(localized: "自然年")
        case (.fixedDays, _): String(localized: "\(interval.days) 天")
        }
    }

    static func price(_ price: SubscriptionPrice) -> String {
        ShortFormat.money(NSDecimalNumber(decimal: price.amount).doubleValue, currency: price.currency)
    }

    static func renewal(_ state: SubscriptionRenewal) -> String {
        switch state {
        case .renews(let day, let days):
            if days == 0 { return String(localized: "今天续费") }
            return state.reminder == .none ? String(localized: "下次续费 · \(Self.day(day))")
                : String(localized: "\(days) 天后续费 · \(Self.day(day))")
        case .expires(let day, let days):
            if days == 0 { return String(localized: "今天到期") }
            return state.reminder == .none ? String(localized: "到期日 · \(Self.day(day))")
                : String(localized: "\(days) 天后到期 · \(Self.day(day))")
        case .expired(let day): return String(localized: "已于 \(Self.day(day)) 到期")
        }
    }

    static func ratio(_ value: Double) -> String {
        value.formatted(.percent.locale(AppLanguage.locale).precision(.fractionLength(0)))
    }
}

/// Local usage of one billing period, added across the plan's pools.
struct PeriodUsage {
    var amounts = SubscriptionAmounts()
    var incomplete = false
    var note = ""

    var partial: Bool { incomplete || amounts.pricedRecords < amounts.records }

    @MainActor static func load(_ intervals: [DateInterval], plan: SubscriptionPlan, pools: [SubscriptionPool], cache: WindowUsageCache,
                                service: TokenDogService, revision: Int, reload: Int) async throws -> [DateInterval: PeriodUsage] {
        var result = [DateInterval: PeriodUsage]()
        for pool in pools {
            let rows = try await cache.load(intervals.map { .init(plan: plan, pool: pool, interval: $0) },
                                            service: service, revision: revision, reload: reload)
            for (interval, row) in rows {
                var usage = result[interval] ?? PeriodUsage()
                usage.amounts.add(row.primary)
                usage.incomplete = usage.incomplete || row.incompleteHistory
                if usage.note.isEmpty { usage.note = row.note }
                result[interval] = usage
            }
        }
        return result
    }
}

struct PeriodValueLine: View {
    let usage: PeriodUsage
    let price: SubscriptionPrice?
    let plan: SubscriptionPlan
    var elapsed: Double?

    var body: some View {
        let amounts = usage.amounts
        VStack(alignment: .leading, spacing: 4) {
            if let price {
                let value = MoneyDisplay.shared.subscriptionValue(amounts.money, price: price)
                let floor = usage.partial || value.missingRate ? "≥ " : ""
                let unpriced = amounts.records > 0 && amounts.money.isEmpty
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text("回本比例").font(Theme.small).foregroundStyle(Theme.muted)
                    Spacer(minLength: 4)
                    Text(unpriced ? String(localized: "无法估值") : value.ratio.map { floor + SubscriptionTermText.ratio($0) } ?? "—")
                        .font(Theme.label.weight(.semibold)).monospacedDigit()
                        .foregroundStyle(!unpriced && (value.ratio ?? 0) >= 1 ? Theme.good : Theme.ink)
                }.lineLimit(1)
                .help(SubscriptionTermSettings.candidatePlans.contains(plan) ? String(localized: "按同期候选用量，未区分订阅与 API key 结算") : "")
                if let ratio = value.ratio, !unpriced { ValueBar(ratio: ratio, elapsed: elapsed) }
                if !unpriced {
                    Text(String(localized: "API 等价 \(floor + ShortFormat.money(value.value, currency: price.currency)) / 订阅 \(SubscriptionTermText.price(price))"))
                        .font(Theme.small).monospacedDigit().foregroundStyle(Theme.muted).lineLimit(1)
                }
                let notes = [
                    unpriced ? String(localized: "本账期的本地记录没有可用价目") : nil,
                    amounts.records == 0 ? String(localized: "本地没有此账期的用量记录") : nil,
                    usage.incomplete ? String(localized: "本地历史不完整") : nil,
                    amounts.pricedRecords > 0 && amounts.pricedRecords < amounts.records ? String(localized: "部分定价") : nil,
                    value.missingRate ? String(localized: "缺月汇率") : nil,
                ].compactMap { $0 }
                if !notes.isEmpty {
                    Text(notes.joined(separator: " · ")).font(Theme.small).foregroundStyle(Theme.muted)
                        .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                        .help(([usage.note] + value.notes).filter { !$0.isEmpty }.joined(separator: "\n"))
                }
            } else {
                Text("未填写这一账期的价格，无法计算回本比例").font(Theme.small).foregroundStyle(Theme.muted)
            }
        }
    }
}

/// The bar measures value against the price. Its scale grows past the price once the plan has paid off.
/// The break-even line marks the price and appears only after break-even; the pace line marks the value
/// needed by now to break even at the end of the period.
private struct ValueBar: View {
    let ratio: Double
    let elapsed: Double?
    var body: some View {
        let scale = max(1, ratio)
        GeometryReader { area in
            Capsule().fill(Theme.layer)
                .overlay(alignment: .leading) {
                    Capsule().fill(ratio >= 1 ? Theme.good : Theme.accent).frame(width: area.size.width * max(0, ratio) / scale)
                }
                .overlay(alignment: .leading) {
                    if ratio >= 1 { marker(at: 1 / scale, width: area.size.width, color: Theme.ink) }
                }
                .overlay(alignment: .leading) {
                    if let elapsed { marker(at: elapsed / scale, width: area.size.width, color: Theme.ink.opacity(0.45)) }
                }
        }.frame(height: 5).padding(.vertical, 2)
            .help(ratio >= 1 ? String(localized: "深色竖线为回本线，浅色竖线为推断线：按匀速回本，到现在应达到的位置")
                             : String(localized: "竖线为推断线：按匀速回本，到现在应达到的位置"))
            .accessibilityHidden(true)
    }

    private func marker(at fraction: Double, width: CGFloat, color: Color) -> some View {
        Rectangle().fill(color).frame(width: 2, height: 9).offset(x: min(width - 2, max(0, width * fraction - 1)))
    }
}

struct SubscriptionTermSummary: View {
    @ObservedObject var center: QuotaCenter
    let key: String
    let now: Date
    let service: TokenDogService?
    let cache: WindowUsageCache
    let revision: Int
    let reload: Int
    let edit: () -> Void
    let openPeriods: () -> Void
    @State private var usage: PeriodUsage?
    @State private var failed = false

    private struct Request: Equatable {
        let interval: DateInterval?
        let plan: SubscriptionPlan?
        let service: ObjectIdentifier?
        let revision: Int
        let reload: Int
    }

    var body: some View {
        if let term = center.subscriptionTerm(for: key) {
            let today = CalendarDay(now)
            let renewal = term.renewal(on: today)
            let period = term.period(containing: today)
            let plan = center.windowPlan(for: key)
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(term.planName).fontWeight(.semibold).lineLimit(1).layoutPriority(1)
                    if let price = period.flatMap(term.price(for:)) ?? term.currentPrice {
                        Text(SubscriptionTermText.price(price) + " · " + SubscriptionTermText.cycle(term.interval, term.intervalCount))
                            .monospacedDigit().foregroundStyle(Theme.muted).lineLimit(1)
                    }
                    Spacer(minLength: 4)
                    Button(action: edit) { Image(systemName: "pencil") }.buttonStyle(.plain).fixedSize()
                        .help("编辑订阅周期").accessibilityLabel("编辑订阅周期")
                }.font(Theme.label)
                HStack(alignment: .firstTextBaseline) {
                    Text(SubscriptionTermText.renewal(renewal)).font(Theme.small.weight(renewal.reminder == .none ? .regular : .semibold))
                        .foregroundStyle(renewal.reminder.color ?? Theme.muted).lineLimit(1).layoutPriority(1)
                    Spacer(minLength: 4)
                    Button(action: openPeriods) {
                        HStack(spacing: 2) {
                            Text("账期")
                            Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold))
                        }.font(Theme.small.weight(.medium)).foregroundStyle(Theme.accent).contentShape(Rectangle())
                    }.buttonStyle(.plain).fixedSize()
                }
                if let period, let plan, service != nil {
                    if let usage {
                        PeriodValueLine(usage: usage, price: term.price(for: period), plan: plan, elapsed: period.elapsedFraction(at: now))
                    } else if failed {
                        Text("同期用量读取失败").font(Theme.small).foregroundStyle(Theme.warning)
                    }
                }
            }
            .padding(10).background(Theme.layer.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
            .task(id: Request(interval: period?.interval(), plan: plan, service: service.map(ObjectIdentifier.init), revision: revision, reload: reload)) {
                guard let interval = period?.interval(), let plan, let service else { usage = nil; return }
                do {
                    let rows = try await PeriodUsage.load([interval], plan: plan, pools: center.subscriptionPools(for: key), cache: cache,
                                                          service: service, revision: revision, reload: reload)
                    try Task.checkCancellation()
                    usage = rows[interval] ?? PeriodUsage()
                    failed = false
                } catch {
                    if !Task.isCancelled { usage = nil; failed = true }
                }
            }
        } else {
            Button(action: edit) { Label("设置订阅周期", systemImage: "creditcard").font(Theme.small.weight(.medium)).foregroundStyle(Theme.accent) }
                .buttonStyle(.plain)
        }
    }
}

struct BillingPeriodList: View {
    @ObservedObject var center: QuotaCenter
    let key: String
    let service: TokenDogService?
    let cache: WindowUsageCache
    let revision: Int
    let reload: Int
    @State private var limit = 12
    @State private var usage: [DateInterval: PeriodUsage] = [:]
    @State private var failed = false

    private struct Request: Equatable {
        let intervals: [DateInterval]
        let plan: SubscriptionPlan?
        let service: ObjectIdentifier?
        let revision: Int
        let reload: Int
    }

    var body: some View {
        if let term = center.subscriptionTerm(for: key) {
            let now = Date.now, today = CalendarDay(now)
            let all = term.periods(through: today)
            let periods = Array(all.prefix(limit))
            let plan = center.windowPlan(for: key)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 8) {
                    Text(String(localized: "按你设置的账期推算 · 首次扣费 \(SubscriptionTermText.day(term.start)) · \(SubscriptionTermText.cycle(term.interval, term.intervalCount))"))
                        .font(Theme.small).foregroundStyle(Theme.muted)
                    if failed { Text("同期用量读取失败").font(Theme.small).foregroundStyle(Theme.warning) }
                    if periods.isEmpty { Text("首次扣费日之后才会出现账期。").font(Theme.small).foregroundStyle(Theme.muted) }
                    ForEach(periods, id: \.self) { period in
                        let current = period == term.period(containing: today)
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: 6) {
                                Text(SubscriptionTermText.day(period.start) + " — " + SubscriptionTermText.day(period.end))
                                    .font(Theme.label.weight(.medium).monospacedDigit())
                                if current { WindowTag(text: String(localized: "本账期"), tone: Theme.accent) }
                                Spacer()
                                if let tokens = usage[period.interval()]?.amounts.tokens {
                                    Text((usage[period.interval()]?.partial == true ? "≥ " : "") + ShortFormat.tokens(tokens) + " token")
                                        .font(Theme.label.weight(.semibold).monospacedDigit())
                                }
                            }
                            if let row = usage[period.interval()], let plan {
                                PeriodValueLine(usage: row, price: term.price(for: period), plan: plan, elapsed: current ? period.elapsedFraction(at: now) : nil)
                            }
                        }.padding(12).background(Theme.surface, in: RoundedRectangle(cornerRadius: 9))
                    }
                    if all.count > periods.count {
                        Button(String(localized: "更多")) { limit += 12 }.buttonStyle(DashboardButton()).frame(maxWidth: .infinity)
                    }
                }
            }
            .task(id: Request(intervals: periods.map { $0.interval() }, plan: plan, service: service.map(ObjectIdentifier.init), revision: revision, reload: reload)) {
                guard let plan, let service, !periods.isEmpty else { return }
                do {
                    let intervals = periods.map { $0.interval() }
                    let rows = try await PeriodUsage.load(intervals, plan: plan, pools: center.subscriptionPools(for: key), cache: cache,
                                                          service: service, revision: revision, reload: reload)
                    try Task.checkCancellation()
                    usage = intervals.reduce(into: [:]) { $0[$1] = rows[$1] ?? PeriodUsage() }
                    failed = false
                } catch {
                    if !Task.isCancelled { failed = true }
                }
            }
        } else {
            ContentUnavailableView("尚未设置订阅周期", systemImage: "creditcard")
        }
    }
}

struct SubscriptionTermSheet: View {
    @ObservedObject var center: QuotaCenter
    let key: String
    @Environment(\.dismiss) private var dismiss
    private let existing: SubscriptionTerm?
    @State private var planName: String
    @State private var interval: BillingInterval
    @State private var count: String
    @State private var basis: BillingBasis
    @State private var start: Date
    @State private var autoRenew: Bool
    @State private var end: Date
    @State private var endEdited: Bool
    @State private var amount: String
    @State private var currency: String
    @State private var effective: Date
    @State private var prices: [SubscriptionPrice]
    @State private var message: String?
    @State private var reading = false

    init(center: QuotaCenter, key: String) {
        self.center = center
        self.key = key
        let term = center.subscriptionTerm(for: key)
        existing = term
        let today = CalendarDay(.now)
        let start = term?.start ?? today
        _planName = State(initialValue: term?.planName ?? "")
        _interval = State(initialValue: term?.interval ?? .month)
        _count = State(initialValue: String(term?.intervalCount ?? 1))
        _basis = State(initialValue: term?.basis ?? .calendar)
        _start = State(initialValue: start.start())
        _autoRenew = State(initialValue: term?.autoRenew ?? true)
        let suggested = Self.suggestedStop(interval: term?.interval ?? .month, count: term?.intervalCount ?? 1,
                                           basis: term?.basis ?? .calendar, start: start)
        _end = State(initialValue: (term?.end ?? suggested).start())
        _endEdited = State(initialValue: term?.end.map { $0 != suggested } ?? false)
        let current = term?.currentPrice
        _amount = State(initialValue: current.map { NSDecimalNumber(decimal: $0.amount).description(withLocale: Locale(identifier: "en_US_POSIX")) } ?? "")
        _currency = State(initialValue: current?.currency ?? "USD")
        _effective = State(initialValue: (current?.effective ?? start).start())
        _prices = State(initialValue: term?.prices ?? [])
    }

    var body: some View {
        SheetScaffold(title: QuotaCenter.title(for: key) + " · " + String(localized: "订阅周期"),
                      subtitle: String(localized: "按你填写的套餐和价格推算续费日期与回本比例。总览和其他总金额只显示 API 等价值。")) {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Button(reading ? String(localized: "正在读取…") : String(localized: "从已连接的账户读取套餐信息")) { readHint() }
                        .buttonStyle(DashboardButton()).disabled(reading)
                    LabeledContent("套餐名称") { TextField("套餐名称", text: $planName).labelsHidden() }
                    LabeledContent("账期") {
                        HStack(spacing: 8) {
                            TextField("倍数", text: $count).labelsHidden().multilineTextAlignment(.center).frame(width: 48)
                            Text(verbatim: "×").foregroundStyle(Theme.muted)
                            SegmentStrip(options: BillingInterval.allCases, value: $interval) { SubscriptionTermText.unit($0) }
                            Spacer()
                        }
                    }
                    LabeledContent("计算方式") {
                        HStack {
                            SegmentStrip(options: BillingBasis.allCases, value: $basis) { SubscriptionTermText.basis($0, interval) }
                            Spacer()
                        }
                    }
                    CalendarField(String(localized: "首次扣费日"), selection: $start, includesTime: false)
                    if let preview {
                        Text(String(localized: "按当前设置：\(preview)")).font(Theme.small).monospacedDigit().foregroundStyle(Theme.muted)
                    }
                    Toggle("自动续费", isOn: $autoRenew)
                    if !autoRenew {
                        HStack(spacing: 10) {
                            CalendarField(String(localized: "到期日"), selection: Binding(get: { expiry }, set: { end = $0; endEdited = true }),
                                          includesTime: false)
                            if endEdited { Button("按账期计算") { endEdited = false }.buttonStyle(.link).font(Theme.small) }
                        }
                    }
                    Divider()
                    LabeledContent("每期价格") {
                        HStack {
                            TextField("每期价格", text: $amount).labelsHidden().frame(width: 140)
                            SegmentStrip(options: SubscriptionPrice.currencies, value: $currency) { $0 }
                            Spacer()
                        }
                    }
                    if !prices.isEmpty {
                        CalendarField(String(localized: "价格生效日"), selection: $effective, includesTime: false)
                        Text("改价时把生效日设为新价格开始的账期，之前的账期仍按原价格计算。").font(Theme.small).foregroundStyle(Theme.muted)
                    }
                    if !prices.isEmpty {
                        Text("已记录的价格").font(Theme.label.weight(.semibold))
                        ForEach(prices, id: \.effective) { price in
                            HStack {
                                Text(SubscriptionTermText.day(price.effective)).monospacedDigit()
                                Text(SubscriptionTermText.price(price)).monospacedDigit()
                                Spacer()
                                Button("移除") { prices.removeAll { $0.effective == price.effective } }.buttonStyle(.link)
                            }.font(Theme.small)
                        }
                    }
                    if let message { Text(message).font(Theme.small).foregroundStyle(Theme.muted) }
                }.textFieldStyle(.roundedBorder).padding(.trailing, 4)
            }.frame(maxHeight: 470)
        } actions: {
            if let existing {
                Button("移除订阅周期", role: .destructive) {
                    do { try center.removeSubscriptionTerm(existing.id); dismiss() } catch { message = String(localized: "未能保存，请检查本机存储空间。") }
                }
            }
            Spacer()
            Button("取消") { dismiss() }
            Button("保存") { save() }.keyboardShortcut(.defaultAction)
        }
        .frame(width: 500)
    }

    /// The end of the period that covers today, or of the first period when it has not started.
    static func suggestedStop(interval: BillingInterval, count: Int, basis: BillingBasis, start: CalendarDay) -> CalendarDay {
        let term = SubscriptionTerm(binding: .init(card: ""), planName: "", interval: interval, intervalCount: count, basis: basis, start: start)
        return term.boundary((term.period(containing: max(CalendarDay(.now), start))?.index ?? 0) + 1)
    }

    private var expiry: Date {
        guard !endEdited, let parsedCount else { return end }
        return Self.suggestedStop(interval: interval, count: parsedCount, basis: basis, start: CalendarDay(start)).start()
    }

    private var parsedCount: Int? {
        Int(count.trimmingCharacters(in: .whitespaces)).flatMap { SubscriptionTerm.counts.contains($0) ? $0 : nil }
    }

    private var preview: String? {
        guard let parsedCount else { return nil }
        let term = SubscriptionTerm(binding: .init(card: key), planName: "", interval: interval, intervalCount: parsedCount,
                                    basis: basis, start: CalendarDay(start))
        return (0...2).map { SubscriptionTermText.day(term.boundary($0)) }.joined(separator: " → ")
    }

    private func readHint() {
        reading = true
        message = nil
        Task {
            await center.refreshForBillingHint(key)
            reading = false
            guard let hint = center.billingHint(for: key) else {
                message = String(localized: "接口没有提供套餐名称或账期日期。")
                return
            }
            var filled = [String]()
            if let name = hint.planName { planName = name; filled.append(String(localized: "套餐名称")) }
            if let from = hint.periodStart {
                start = CalendarDay(from).start()
                filled.append(String(localized: "首次扣费日"))
                if let to = hint.periodEnd {
                    let days = CalendarDay(from).days(until: CalendarDay(to))
                    for unit in BillingInterval.allCases where abs(days - unit.days) <= unit.months * 2 { interval = unit; count = "1" }
                }
            }
            message = filled.isEmpty ? String(localized: "接口没有提供套餐名称或账期日期。")
                : String(localized: "已填入：\(filled.joined(separator: "、"))。请核对后保存。")
        }
    }

    private func save() {
        let name = planName.trimmingCharacters(in: .whitespacesAndNewlines)
        let text = amount.trimmingCharacters(in: .whitespaces)
        let first = CalendarDay(start), stop = CalendarDay(expiry)
        guard !name.isEmpty else { message = String(localized: "请填写套餐名称。"); return }
        guard let parsedCount else { message = String(localized: "账期倍数请填写 1–36 的整数。"); return }
        guard autoRenew || stop > first else { message = String(localized: "到期日须晚于首次扣费日。"); return }
        var recorded = prices
        if !text.isEmpty {
            guard text.range(of: #"^[0-9]+(\.[0-9]{1,2})?$"#, options: .regularExpression) != nil,
                  let value = Decimal(string: text, locale: Locale(identifier: "en_US_POSIX")) else {
                message = String(localized: "价格请填写数字，最多两位小数。"); return
            }
            let day = prices.isEmpty ? first : CalendarDay(effective)
            recorded.removeAll { $0.effective == day }
            recorded.append(SubscriptionPrice(effective: day, amount: value, currency: currency))
        }
        if let earliest = recorded.indices.min(by: { recorded[$0].effective < recorded[$1].effective }), recorded[earliest].effective > first {
            recorded[earliest].effective = first
        }
        let term = SubscriptionTerm(id: existing?.id ?? UUID(), binding: existing?.binding ?? .init(card: key), planName: name,
                                    interval: interval, intervalCount: parsedCount, basis: basis, start: first, autoRenew: autoRenew,
                                    end: autoRenew ? nil : stop, prices: recorded)
        do { try center.saveSubscriptionTerm(term); dismiss() } catch { message = String(localized: "未能保存，请检查本机存储空间。") }
    }
}
