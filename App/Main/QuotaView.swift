import SwiftUI
import TokenDogCore

struct QuotaView: View {
    @ObservedObject private var center = QuotaCenter.shared
    @State private var provider: QuotaProvider = .go
    @State private var key = ""
    @State private var org = ""
    @State private var message: String?
    @State private var cursorForm = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                HStack {
                    VStack(alignment: .leading) {
                        Text("订阅与额度").font(.largeTitle.bold())
                        Text("额度快照按服务商的窗口和单位展示。").foregroundStyle(.secondary)
                    }
                    Spacer()
                    Picker("刷新间隔", selection: $center.minutes) {
                        Text("仅手动").tag(0)
                        ForEach([5, 15, 30], id: \.self) { Text("\($0) 分钟").tag($0) }
                    }.frame(width: 175)
                    Button("立即刷新") { center.refreshAll() }.disabled(center.enabled.isEmpty)
                }
                GroupBox("已观测额度") {
                    VStack(alignment: .leading, spacing: 12) {
                        Picker("菜单栏与灵动岛关注", selection: $center.pinned) {
                            Text("自动").tag("")
                            ForEach(QuotaProvider.allCases, id: \.self) { Text($0.label).tag($0.rawValue) }
                            Text("Codex").tag("codex")
                            Text("Cursor").tag("cursor")
                        }
                        if center.snapshots.isEmpty && center.codexWindows.isEmpty {
                            Text("尚无快照。可手动记录 Cursor 额度，或为指定服务启用只读查询。")
                                .foregroundStyle(.secondary)
                        }
                        ForEach(QuotaProvider.allCases, id: \.self) { provider in
                            if let snap = center.snapshots[provider.rawValue] {
                                snapshotView(snap, title: provider.label)
                            }
                        }
                        if let cursor = center.snapshots["cursor"] { snapshotView(cursor, title: "Cursor") }
                        ForEach(Array(center.codexWindows.enumerated()), id: \.offset) { _, row in
                            VStack(alignment: .leading) {
                                Text("Codex · \(row.label ?? row.limitID) · \(row.windowMinutes.map { "\($0) 分钟" } ?? row.slot)")
                                Text(row.usedPercent.map { "已用 \($0.formatted())%" } ?? "比例未知")
                                Text("本地观测于 \(row.observedAt.formatted())" + (row.resetsAt.map { " · 重置 \($0.formatted())" } ?? ""))
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        Button("从 Cursor / Grok 官方页面录入…") { cursorForm = true }
                    }.frame(maxWidth: .infinity, alignment: .leading).padding(8)
                }
                GroupBox("联网读取") {
                    VStack(alignment: .leading, spacing: 12) {
                        Picker("平台", selection: $provider) {
                            ForEach(QuotaProvider.allCases, id: \.self) { Text($0.label).tag($0) }
                        }
                        if provider == .devin {
                            TextField("组织 ID（org-… 或 org_…）", text: $org)
                            Text("使用你在 Devin 官方用量页面手动取得的组织 ID 与 Bearer，仅发送到 app.devin.ai。")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        SecureField(provider == .devin ? "网页登录会话 Bearer" : "API Key", text: $key)
                        HStack {
                            Button("保存至钥匙串并查询") {
                                do { try center.configure(provider, key: key, org: org); key = ""; org = ""; message = nil }
                                catch { message = error.localizedDescription }
                            }.disabled(key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                            if center.enabled.contains(provider) {
                                Button("立即查询") { center.refresh(provider) }
                                Button("停用") { center.setEnabled(false, provider) }
                            } else if center.snapshots[provider.rawValue] != nil {
                                Button("恢复查询") { center.setEnabled(true, provider); center.refresh(provider) }
                            }
                            Button("移除凭据") {
                                do { try center.forget(provider); message = nil } catch { message = error.localizedDescription }
                            }
                        }
                        Text(message ?? center.status[provider] ?? (center.enabled.contains(provider) ? "已启用" : "联网读取已关闭"))
                            .font(.caption).foregroundStyle(.secondary)
                    }.textFieldStyle(.roundedBorder).padding(8)
                }
                UsageCalculator()
            }.padding(24)
        }
        .onChange(of: provider) { _, _ in key = ""; org = ""; message = nil }
        .sheet(isPresented: $cursorForm) { CursorQuotaForm(center: center) }
    }

    private func snapshotView(_ snap: QuotaSnapshot, title: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text([title, snap.plan].compactMap { $0 }.joined(separator: " · ")).font(.headline)
            Text("观测于 \(snap.observedAt.formatted())").font(.caption).foregroundStyle(.secondary)
            if let available = snap.available { Text(available ? "账户可用" : "账户不可用").font(.caption) }
            ForEach(Array(snap.metrics.enumerated()), id: \.offset) { _, item in
                HStack {
                    Text(item.label)
                    Spacer()
                    if item.unit == "%" {
                        Text("已用 \(item.value.formatted())% · 剩余 \((100 - item.value).formatted())%")
                    } else { Text("\(item.value.formatted()) \(item.unit)") }
                    if let reset = item.reset { Text("重置 \(reset.formatted())").foregroundStyle(.secondary) }
                }.font(.callout).monospacedDigit()
            }
        }
    }
}

private struct CursorQuotaForm: View {
    let center: QuotaCenter
    @Environment(\.dismiss) private var dismiss
    @State private var unified = false
    @State private var fields: [String: String] = [:]
    @State private var resets: [String: String] = [:]
    @State private var observed = Date.now
    @State private var preview: QuotaSnapshot?
    @State private var error: String?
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
            Text("从 Usage / Spending 复制数字；百分比填写已用比例，未知项留空。").foregroundStyle(.secondary)
            DatePicker("页面观测时间", selection: $observed, in: ...Date.now)
            ForEach(slots.map(\.0), id: \.self) { label in
                HStack {
                    Text(label).frame(width: 135, alignment: .leading)
                    TextField(slots.first { $0.0 == label }?.1 ?? "", text: binding(label, reset: false))
                    if slots.first(where: { $0.0 == label })?.1 == "%" {
                        TextField("重置时间 ISO 8601（选填）", text: binding(label, reset: true))
                    }
                }
            }
            if let preview {
                Divider()
                Text("将保存 \(preview.metrics.count) 项：\(preview.metrics.map { "\($0.label) \($0.value.formatted())\($0.unit)" }.joined(separator: "，"))")
            }
            if let error { Text(error).foregroundStyle(.red) }
            HStack {
                Button("取消") { dismiss() }; Spacer()
                Button("预览") { inspect() }
                Button("确认保存", action: save).disabled(preview == nil)
            }
        }.frame(width: 560).padding(24).textFieldStyle(.roundedBorder)
        .onChange(of: unified) { _, _ in preview = nil; error = nil; fields = [:]; resets = [:] }
        .onChange(of: observed) { _, _ in preview = nil }
    }

    private func binding(_ key: String, reset: Bool) -> Binding<String> {
        Binding { (reset ? resets : fields)[key] ?? "" } set: {
            if reset { resets[key] = $0 } else { fields[key] = $0 }
            preview = nil
        }
    }

    private func save() {
        guard let snapshot = preview else { return }
        do { try center.keep(snapshot, key: "cursor"); dismiss() }
        catch { self.error = error.localizedDescription }
    }

    private func inspect() {
        preview = nil; error = nil
        var metrics: [QuotaMetric] = []
        for (label, unit) in slots {
            let text = (fields[label] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }
            guard let value = Double(text.replacingOccurrences(of: "%", with: "")), value.isFinite,
                  value >= 0, unit != "%" || value <= 100 else { error = "\(label) 数值无效"; return }
            let raw = (resets[label] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let date = ISO8601DateFormatter().date(from: raw)
            if !raw.isEmpty && date == nil { error = "\(label) 重置时间须带时区"; return }
            metrics.append(QuotaMetric(label, value, unit, date))
        }
        guard !metrics.isEmpty else { error = "请填写至少一项值"; return }
        preview = QuotaSnapshot(observedAt: observed, metrics: metrics, plan: unified ? "The X Subscription" : "旧版 Cursor")
    }
}
