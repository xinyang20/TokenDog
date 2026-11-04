import SwiftUI
import TokenDogCore

struct QuotaDisplayLine: Identifiable {
    let id: String
    let label: String
    let usedPercent: Double?
    let value: String
    let reset: Date?
    let observedAt: Date
}

extension QuotaCenter {
    func lines(for key: String) -> [QuotaDisplayLine] {
        if key == "codex" {
            return codexWindows.map { window in
                let label: String
                switch window.windowMinutes {
                case 300: label = "5 小时"
                case 10_080: label = "每周"
                case let n?: label = n % 60 == 0 ? "\(n / 60) 小时" : "\(n) 分钟"
                case nil: label = window.slot == "primary" ? "主要窗口" : "次要窗口"
                }
                return QuotaDisplayLine(id: "\(window.limitID)/\(window.slot)", label: [window.label, label].compactMap { $0 }.joined(separator: " · "),
                    usedPercent: window.usedPercent, value: window.usedPercent.map { "\($0.formatted())%" } ?? "未知",
                    reset: window.resetsAt, observedAt: window.observedAt)
            }
        }
        guard let snap = snapshots[key] else { return [] }
        var lines = snap.metrics.enumerated().map { i, item in
            QuotaDisplayLine(id: "\(key)/\(i)", label: item.label, usedPercent: item.unit == "%" ? item.value : nil,
                value: item.unit == "%" ? "\(item.value.formatted())%" : "\(item.value.formatted(.number.precision(.fractionLength(2)))) \(item.unit)",
                reset: item.reset, observedAt: snap.observedAt)
        }
        for sample in snap.windowSamples ?? [] {
            let metric: (String, SubscriptionAmount)
            if let cap = sample.resolvedCap { metric = (cap.isDerived ? "估计上限" : "上限", cap) }
            else if let used = sample.resolvedUsed { metric = ("已用", used) }
            else if let left = sample.resolvedRemaining { metric = ("剩余", left) }
            else { continue }
            let quantity = metric.0 + " " + metric.1.value.formatted() + " " + metric.1.unit
            let match = lines.firstIndex { $0.label == sample.label }
            let existing = match.map { lines[$0] }
            let value = [existing?.value, quantity].compactMap { $0 }.joined(separator: " · ")
            let line = QuotaDisplayLine(id: existing?.id ?? "\(key)/\(sample.windowKey)", label: sample.label,
                usedPercent: sample.percentUsed, value: value, reset: sample.resetsAt, observedAt: sample.observedAt)
            if let match { lines[match] = line } else { lines.append(line) }
        }
        return lines
    }
    var favorites: [QuotaDisplayLine] {
        let keys = pinned.isEmpty ? ["codex", "cursor"] + QuotaProvider.allCases.map(\.rawValue) : [pinned]
        return Array(keys.flatMap { key in lines(for: key).map { line in
            QuotaDisplayLine(id: line.id, label: (QuotaProvider(rawValue: key)?.label ?? key.capitalized) + " · " + line.label,
                usedPercent: line.usedPercent, value: line.value, reset: line.reset, observedAt: line.observedAt)
        } }.prefix(3))
    }
}

struct MeterLine: View {
    let item: QuotaDisplayLine
    var now: Date = .now
    var showsObservation = false
    private var level: Color {
        guard let percentage = item.usedPercent else { return Theme.muted }
        return percentage < 70 ? Theme.good : percentage < 90 ? Theme.warning : Theme.danger
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack { Text(item.label); Spacer(); Text(item.value).monospacedDigit().fontWeight(.semibold) }.font(Theme.label)
            if let used = item.usedPercent { ProgressView(value: max(0, min(100, used)), total: 100).tint(level) }
            if let reset = item.reset {
                let minutes = Int(ceil(max(0, reset.timeIntervalSince(now)) / 60))
                Text(minutes == 0 ? "已到重置时刻，等待新观测" : minutes < 60 ? "\(minutes) 分钟后重置" : "\(minutes / 60) 小时 \(minutes % 60) 分后重置")
                    .font(Theme.small).foregroundStyle(.secondary)
            } else if item.usedPercent != nil {
                Text("重置时间未知").font(Theme.small).foregroundStyle(.secondary)
            }
            if showsObservation {
                Text("本窗口观测于 " + item.observedAt.formatted(.relative(presentation:.numeric)))
                    .font(Theme.small).foregroundStyle(.secondary).help(item.observedAt.formatted())
            }
        }
    }
}

struct QuotaCardPresentation {
    let label: String
    let guidance: String?
    let partial: String?
    let stale: Bool

    init(key: String, lines: [QuotaDisplayLine], snapshot: QuotaSnapshot?, refreshing: Bool,
         failed: QuotaProblem?, connected: Bool, configured: Bool, minutes: Int, now: Date) {
        let maxAge = Double(max(15, minutes * 2) * 60)
        stale = lines.contains { now.timeIntervalSince($0.observedAt) > maxAge || ($0.reset ?? .distantFuture) <= now }
        let present = Set(lines.map { $0.label.components(separatedBy: " · ").first ?? $0.label })
        let expected: [(String, [String])]
        switch QuotaProvider(rawValue: key) {
        case .go: expected = [("5 小时", ["5 小时"]), ("周", ["本周","每周"]), ("月", ["本月","每月"])]
        case .glmCN, .glmGlobal: expected = [("5 小时", ["5 小时"]), ("周", ["本周","每周"])]
        default: expected = []
        }
        let missing = expected.compactMap { name, options in present.isDisjoint(with:options) ? name : nil }
        if !lines.isEmpty && !missing.isEmpty {
            partial = "未提供" + missing.joined(separator:"、") + "窗口，相关额度未知。"
        } else if key == "codex", lines.contains(where:{ $0.usedPercent == nil }) {
            partial = "部分窗口没有已用比例。仍可查看来源提供的窗口时长或重置时间。"
        } else if key == QuotaProvider.devin.rawValue, !lines.isEmpty, lines.allSatisfy({ $0.usedPercent == nil }) {
            partial = "本次仅提供余额，未取得日或周窗口。"
        } else { partial = nil }

        if refreshing { label = "正在刷新"; guidance = nil }
        else if let failed { label = failed.label; guidance = failed.action }
        else if let provider = QuotaProvider(rawValue:key), !connected {
            label = configured ? "读取已停用" : "未连接"
            guidance = configured ? "可在管理连接中重新启用读取。" : "连接\(provider.label)后可读取账户额度。"
        } else if snapshot?.available == false {
            label = "账户不可用"; guidance = "服务商报告账户当前不可用。请在官方账务页面核对余额与账户状态。"
        } else if lines.isEmpty {
            label = key == "cursor" ? "待录入" : key == "codex" ? "无本地快照" : "等待刷新"
            guidance = key == "cursor" ? "从订阅页面录入可见的窗口或余额。" :
                key == "codex" ? "在数据来源中启用 Codex，再读取带额度窗口的会话。" : "请点击「立即刷新」取得首次观测。"
        } else if stale {
            label = "数据陈旧"
            guidance = key == "cursor" ? "请从官方页面重新录入快照。" : key == "codex" ? "等待 Codex 产生新的本地额度快照。" : "请刷新以获取最新窗口。"
        } else if partial != nil { label = "部分可用"; guidance = nil }
        else { label = "正常"; guidance = nil }
    }
}

struct QuotaView: View {
    @ObservedObject private var center: QuotaCenter
    let service: TokenDogService?
    let codexRoot: URL?
    let ledgerRevision: Int
    init(center: QuotaCenter = .shared, service: TokenDogService? = nil, codexRoot: URL? = nil, ledgerRevision: Int = 0) {
        self.center = center
        self.service = service
        self.codexRoot = codexRoot
        self.ledgerRevision = ledgerRevision
    }
    @Environment(\.openSettings) private var openSettings
    @State private var connect: QuotaProvider?
    @State private var cursor = false
    @State private var calculator: String?
    @State private var showsWindows = false
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.spacing) {
                HStack { PageHeading(title: "额度", subtitle: "按账户的服务窗口查看已用比例、余额和下次重置时间。"); Spacer()
                    Button { showsWindows = true } label: { Label("订阅窗口账本", systemImage: "calendar") }
                    Button { center.refreshAll() } label: { Label("立即刷新", systemImage: "arrow.clockwise") }.disabled(center.enabled.isEmpty)
                }
                if center.demoState == .loading {
                    ProgressView("正在读取额度快照…")
                } else if center.demoState == .failed {
                    ContentUnavailableView { Label("额度暂时不可用", systemImage: "wifi.exclamationmark") } description: {
                        Text("请检查联网权限或账户凭据后重试。上一次有效快照将保留。")
                    } actions: { Button("打开设置") { openSettings() } }
                } else {
                    if center.snapshots.isEmpty && center.codexWindows.isEmpty {
                        SectionHeading(title: "还没有额度快照", detail: "读取 Codex 本地来源，录入 Cursor，或连接下方的服务。")
                    }
                    TimelineView(.periodic(from: .now, by: 60)) { timeline in
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 255), spacing: Theme.spacing)], alignment: .leading, spacing: Theme.spacing) {
                            ForEach(["codex","cursor"] + QuotaProvider.allCases.map(\.rawValue), id: \.self) { key in
                                quotaCard(key, now: timeline.date)
                            }
                        }
                    }
                }
            }.padding(Theme.pagePadding)
        }.background(Theme.background)
        .sheet(item: $connect) { provider in QuotaConnectionSheet(provider: provider, center: center) }
        .sheet(isPresented: $cursor) { CursorQuotaForm(center: center) }
        .sheet(isPresented: $showsWindows) { SubscriptionWindowsView(center: center, service: service, codexRoot: codexRoot, ledgerRevision: ledgerRevision) }
    }
    private func quotaCard(_ key: String, now: Date) -> some View {
        let lines = center.lines(for: key), provider = QuotaProvider(rawValue: key)
        let observed = lines.map(\.observedAt).max()
        let issue = provider.flatMap { center.problems[$0] }
        let presentation = QuotaCardPresentation(key:key,lines:lines,snapshot:center.snapshots[key],
            refreshing:provider.map { center.status[$0] == "正在刷新" } ?? false, failed:issue,
            connected:provider.map(center.enabled.contains) ?? false, configured:provider.map(center.hasStoredConfiguration) ?? false,
            minutes:center.minutes, now:now)
        return Card {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text(provider?.label ?? (key == "cursor" ? "Cursor" : "Codex")).font(Theme.heading); Spacer()
                    Text(presentation.label).font(Theme.small)
                        .foregroundStyle(issue != nil ? Theme.danger : presentation.label == "正常" ? Theme.good : Theme.muted)
                }
                if let help = presentation.guidance { Text(help).font(Theme.small).foregroundStyle(Theme.muted) }
                if let plan = center.snapshots[key]?.plan { Text(plan).font(Theme.label).foregroundStyle(Theme.muted) }
                ForEach(lines) { MeterLine(item: $0, now: now, showsObservation:Set(lines.map(\.observedAt)).count > 1) }
                if let partial = presentation.partial { Text(partial).font(Theme.small).foregroundStyle(Theme.warning) }
                if let observed {
                    Text((presentation.stale || issue != nil ? "保留的最近观测 · " : "最近观测 · ") + observed.formatted(.relative(presentation: .numeric)))
                        .font(Theme.small).foregroundStyle(Theme.muted).help(observed.formatted())
                }
                HStack {
                    Button(key == "cursor" ? "录入快照" : key == "codex" ? "数据来源" : provider.map(center.hasStoredConfiguration) == true ? "管理连接" : "连接") {
                        if key == "cursor" { cursor = true }
                        else if let provider { connect = provider }
                        else { openSettings() }
                    }.buttonStyle(.link)
                    Spacer()
                    Button { calculator = key } label: { Image(systemName: "function") }.help("额度换算")
                        .popover(isPresented: Binding(get: { calculator == key }, set: { if !$0 { calculator = nil } })) {
                            UsageCalculator(percent: lines.compactMap(\.usedPercent).first)
                        }
                }
            }
        }
    }
}

extension QuotaProvider: @retroactive Identifiable { public var id: String { rawValue } }

private struct CursorQuotaForm: View {
    let center: QuotaCenter
    @Environment(\.dismiss) private var dismiss
    @State private var unified = false
    @State private var fields: [String: String] = [:]
    @State private var limits: [String: String] = [:]
    @State private var units: [String: String] = [:]
    @State private var starts: [String: Date] = [:]
    @State private var resets: [String: Date] = [:]
    @State private var showBounds = false
    @State private var newAccount = false
    @State private var observed = Date.now
    @State private var preview: QuotaSnapshot?
    @State private var previewWindows: [SubscriptionWindowSample] = []
    @State private var error: String?
    @State private var saving = false
    private var slots: [(String, String)] {
        unified ? [("共享周池", "%"), ("预付余额", "USD"), ("月度额外消费上限", "USD")] :
            [("Cursor Models（月）", "%"), ("Other Models（月）", "%"), ("Grok Bot（周）", "%")]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("录入官方页面可见字段").font(.title2.bold())
            Picker("套餐", selection: $unified) {
                Text("旧版 Cursor").tag(false)
                Text("The X Subscription").tag(true)
            }.pickerStyle(.segmented)
            Toggle("录入另一账户，开启独立历史", isOn: $newAccount).font(Theme.small)
            Text("从 Usage / Spending 复制数字；百分比填写已用比例，未知项留空。").foregroundStyle(.secondary)
            DatePicker("页面观测时间", selection: $observed, in: ...Date.now)
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Toggle("展开绝对上限和窗口起始时间字段", isOn: $showBounds).font(Theme.label)
                    ForEach(slots, id: \.0) { slot in entryField(slot.0, unit: slot.1) }
                }
            }.frame(maxHeight: 385)
            if let preview {
                Divider()
                Text(([preview.plan ?? "Cursor"] + preview.metrics.map { "\($0.label) \($0.value.formatted()) \($0.unit)" })
                    .joined(separator: " · ")).font(Theme.small)
                ForEach(previewWindows, id: \.windowKey) { sample in
                    Text(CursorWindowDraft.summary(sample)).font(Theme.small)
                }
            }
            if let error { Text(error).foregroundStyle(.red) }
            HStack {
                Button("取消") { dismiss() }; Spacer()
                Button("预览") { inspect() }
                Button(saving ? "正在保存…" : "确认保存", action: save).disabled(preview == nil)
            }
        }.frame(width: 625).padding(24).textFieldStyle(.roundedBorder)
        .disabled(saving).interactiveDismissDisabled(saving)
        .onChange(of: unified) { _, _ in preview = nil; error = nil; fields = [:]; resets = [:]; starts = [:]; limits = [:]; units = [:] }
        .onChange(of: observed) { _, _ in preview = nil }
        .onChange(of: limits) { _, _ in preview = nil }
        .onChange(of: units) { _, _ in preview = nil }
        .onChange(of: newAccount) { _, _ in preview = nil }
    }

    private func entryField(_ label: String, unit: String) -> some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(label).font(Theme.label.weight(.semibold))
                    Spacer()
                    TextField(unit == "%" ? "已用 %" : unit, text: binding(label)).frame(width: 110)
                }
                if unit == "%" {
                    dateField("重置时间", for: label, dates: $resets)
                    if showBounds {
                        dateField("起始时间", for: label, dates: $starts)
                        HStack {
                            Text("绝对上限").font(Theme.small)
                            TextField("页面数值", text: Binding(get: { limits[label] ?? "" }, set: { limits[label] = $0 })).frame(width: 110)
                            TextField("单位（如请求）", text: Binding(get: { units[label] ?? "" }, set: { units[label] = $0 })).frame(width: 135)
                        }
                    }
                }
            }.padding(3)
        }
    }

    private func dateField(_ title: String, for label: String, dates: Binding<[String: Date]>) -> some View {
        HStack {
            Toggle(title, isOn: Binding(get: { dates.wrappedValue[label] != nil }, set: { on in
                dates.wrappedValue[label] = on ? observed : nil
                preview = nil
            })).font(Theme.small)
            if dates.wrappedValue[label] != nil {
                DatePicker(title, selection: Binding(get: { dates.wrappedValue[label] ?? observed }, set: {
                    dates.wrappedValue[label] = $0; preview = nil
                })).labelsHidden()
            }
        }
    }

    private func binding(_ key: String) -> Binding<String> {
        Binding { fields[key] ?? "" } set: {
            fields[key] = $0
            preview = nil
        }
    }

    private func save() {
        guard !saving, let snapshot = preview else { return }
        let windows = previewWindows, separateAccount = newAccount
        saving = true
        error = nil
        Task {
            defer { saving = false }
            do {
                try await center.keepCursor(snapshot, windowSamples: windows, newScope: separateAccount)
                dismiss()
            } catch {
                self.error = "未能保存手动快照。请检查本机存储空间和数据目录权限，再点击「确认保存」。"
            }
        }
    }

    private func inspect() {
        preview = nil; error = nil
        var metrics: [QuotaMetric] = []
        var windows: [SubscriptionWindowSample] = []
        for (label, unit) in slots {
            let text = (fields[label] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if unit == "%" {
                do {
                    if let window = try CursorWindowDraft.sample(label:label, unified:unified, observed:observed,
                        percent:text, cap:limits[label] ?? "", unit:units[label] ?? "", start:starts[label], end:resets[label]) {
                        windows.append(window)
                        if let value = window.percentUsed { metrics.append(QuotaMetric(label, value, unit, resets[label])) }
                    }
                } catch { self.error = "\(label) · " + error.localizedDescription; return }
            } else if !text.isEmpty {
                guard let value = Double(text), value.isFinite, value >= 0 else { error = "\(label) 数值无效"; return }
                metrics.append(QuotaMetric(label, value, unit))
            }
        }
        guard !metrics.isEmpty || !windows.isEmpty else { error = "请填写至少一项官方页面可见字段"; return }
        previewWindows = windows
        preview = QuotaSnapshot(observedAt: observed, metrics: metrics, plan: unified ? "The X Subscription" : "旧版 Cursor")
    }
}

enum CursorWindowDraft {
    private struct InvalidField: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    static func sample(label: String, unified: Bool, observed: Date, percent: String, cap: String,
                       unit: String, start: Date?, end: Date?) throws -> SubscriptionWindowSample? {
        let raw = percent.trimmingCharacters(in: .whitespacesAndNewlines)
        let rawCap = cap.trimmingCharacters(in: .whitespacesAndNewlines)
        let unit = unit.trimmingCharacters(in: .whitespacesAndNewlines)
        if raw.isEmpty && rawCap.isEmpty && unit.isEmpty && start == nil && end == nil { return nil }
        guard !raw.isEmpty || !rawCap.isEmpty else {
            throw InvalidField(message: "请提供已用比例或绝对上限，单独的日期无法构成额度观测。")
        }
        let number = raw.hasSuffix("%") ? String(raw.dropLast()) : raw
        let fraction = Double(number)
        if !raw.isEmpty && !(fraction.map { $0.isFinite && (0...100).contains($0) } ?? false) {
            throw InvalidField(message: "已用比例须在 0–100% 之间。")
        }
        let limit = Double(rawCap)
        if !rawCap.isEmpty || !unit.isEmpty {
            guard let limit, limit.isFinite && limit >= 0, !unit.isEmpty, unit != "%", unit != "％" else {
                throw InvalidField(message: "请同时填写非负的绝对上限和页面标明的原始单位。")
            }
        }
        if let start, let end, start >= end { throw InvalidField(message: "起始时间须早于重置时间。") }
        let pool: SubscriptionPool
        let cycle: SubscriptionCycle
        switch (unified, label) {
        case (true, "共享周池"): (pool, cycle) = (.shared, .weekly)
        case (false, "Cursor Models（月）"): (pool, cycle) = (.cursorModels, .monthly)
        case (false, "Other Models（月）"): (pool, cycle) = (.otherModels, .monthly)
        case (false, "Grok Bot（周）"): (pool, cycle) = (.grokBot, .weekly)
        default: throw InvalidField(message: "无法确定当前套餐的额度池。")
        }
        return SubscriptionWindowSample(plan: unified ? .xSubscription : .cursorLegacy, pool: pool,
            scope: "", windowKey: pool.rawValue, label: label, cycle: cycle, observedAt: observed,
            startsAt: start, resetsAt: end, percentUsed: fraction, cap: limit, unit: unit.isEmpty ? nil : unit, origin: .manual)
    }

    static func summary(_ sample: SubscriptionWindowSample) -> String {
        var fields = [sample.label]
        if let cap = sample.cap, let unit = sample.unit { fields.append("上限 \(cap.formatted()) \(unit)") }
        if let start = sample.startsAt { fields.append("起始 " + start.formatted(date: .numeric, time: .shortened)) }
        if let end = sample.resetsAt { fields.append("重置 " + end.formatted(date: .numeric, time: .shortened)) }
        return fields.joined(separator: " · ")
    }
}
