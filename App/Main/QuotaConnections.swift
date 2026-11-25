import SwiftUI
import TokenDogCore

struct QuotaConnections: View {
    @ObservedObject var center: QuotaCenter
    @ObservedObject var store: DesktopStore
    @State private var selected: QuotaProvider?
    @State private var googleSettings = false
    @State private var manualFactory = false
    var body: some View {
        PageHeading(title: String(localized: "联网额度"), subtitle: String(localized: "手动填写的凭据保存在本机加密凭据库，每个平台可独立关闭。"))
        SettingsGroup(String(localized: "读取本机登录")) {
            ForEach(QuotaCenter.desktopKeys, id: \.self) { key in
                SettingsLine {
                    account(key: key, title: ["antigravity": "Antigravity", "googleCredits": "Google AI credits", "codex": String(localized: "Codex 账户"), "cursor": String(localized: "Cursor 账户")][key] ?? String(localized: "Claude Code 账户")) {
                        Text(["antigravity": "agy /usage", "googleCredits": "agy /credits", "codex": String(localized: "通过本机 codex app-server 读取当前限额"),
                              "cursor": String(localized: "首次取得的访问令牌保存在本机加密凭据库，失效后重新读取 Cursor 登录")][key]
                             ?? String(localized: "从钥匙串读取 Claude Code 的访问令牌，仅查询 api.anthropic.com 的订阅额度；令牌保存在本机加密凭据库，不刷新登录"))
                            .foregroundStyle(Theme.muted)
                        if let state = desktopState(key) { Text(state.text).foregroundStyle(state.problem ? Theme.warning : Theme.good) }
                    }
                } control: {
                    Toggle("自动读取", isOn: Binding(get: { center.desktopEnabled.contains(key) },
                                                   set: { center.setDesktopEnabled(key, $0) }))
                        .toggleStyle(ThemedSwitchStyle()).disabled(center.demoState != nil)
                }
            }
        }
        SettingsGroup(String(localized: "手动配置凭据")) {
            ForEach(QuotaProvider.allCases, id: \.self) { provider in
                SettingsLine {
                    account(key: provider.rawValue, title: provider.label) {
                        Text(center.status[provider] ?? (center.enabled.contains(provider) ? String(localized: "已连接") : String(localized: "未启用")))
                            .foregroundStyle(Theme.muted)
                    }
                } control: {
                    if provider == .factory { Button("手动记录") { manualFactory = true } }
                    if provider == .geminiWeb {
                        Button("Google One") { googleSettings = true }.disabled(center.demoState != nil)
                    }
                    Button(center.enabled.contains(provider) ? String(localized: "管理") : String(localized: "连接")) { selected = provider }
                }
            }
        }
        SettingsGroup(String(localized: "额度显示")) {
            SettingsToggle(String(localized: "显示同期本地用量"), isOn: $center.showsWindowUsage)
        }
        SettingsGroup(String(localized: "刷新时机"), footer: String(localized: "账户额度的刷新独立于本地文件扫描。")) {
            SettingsToggle(String(localized: "打开主窗口或菜单栏面板时刷新"),
                           detail: String(localized: "按下方间隔检查各账户的额度，同时更新本地账本。"), isOn: $store.refreshOnOpen)
            SettingsRow(String(localized: "刷新账户额度")) {
                ThemedPicker("刷新账户额度", selection: $center.minutes, values: [0, 5, 15, 30]) {
                    $0 == 0 ? String(localized: "仅手动") : String(localized: "\($0) 分钟")
                }.labelsHidden()
            }
        }
        .sheet(isPresented: $googleSettings) { GoogleOneSettings(center: center) }
        .sheet(item: $selected) { QuotaConnectionSheet(provider: $0, center: center) }
        .sheet(isPresented: $manualFactory) { OfficialWindowEntry(center: center, plan: .factory) }
    }

    private func account<Detail: View>(key: String, title: String, @ViewBuilder detail: () -> Detail) -> some View {
        HStack(alignment: .top, spacing: 12) {
            ProviderTile(key: key, size: 26)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(Theme.body.weight(.medium)).foregroundStyle(Theme.ink)
                Group { detail() }.font(Theme.small).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func desktopState(_ key: String) -> (text: String, problem: Bool)? {
        guard center.desktopEnabled.contains(key) else { return nil }
        if center.desktopRefreshing.contains(key) { return (String(localized: "正在刷新"), false) }
        if let issue = center.displayedIssue(key) { return (issue.label + "。" + issue.action, true) }
        let observed = center.displayedSnapshot(key)?.observedAt ?? center.lines(for: key).map(\.observedAt).max()
        return observed.map { (String(localized: "最近读取 \(QuotaClock.time($0))"), false) }
    }
}

struct QuotaConnectionSheet: View {
    let provider: QuotaProvider
    @ObservedObject var center: QuotaCenter
    @Environment(\.dismiss) private var dismiss
    @State private var key = ""
    @State private var org = ""
    @State private var issue: String?
    @State private var saving = false
    @State private var sameAccount = false
    @State private var unreadable = false
    @State private var confirmReset = false
    private var steps: [String] {
        switch provider {
        case .factory: [String(localized: "在 Factory 账户的 API Keys 页面创建个人 Key。"), String(localized: "仅向 api.factory.ai 查询额度、账期和账户。也可从 /limits 手动录入窗口。")]
        case .geminiWeb: [String(localized: "在本机填写 Gemini Apps 会话 Cookie，仅用于查询网页额度。")]
        case .devin: [
            String(localized: "登录 Devin 官网，选择组织，进入 Settings → Usage & limits。"),
            String(localized: "在浏览器开发者工具的 Network 中找到成功的 billing/quota/usage 请求。"),
            String(localized: "从该请求复制 Authorization 的 Bearer 和 x-cog-org-id，分别粘贴到下方。"),
            String(localized: "点击连接。TokenDog 仅向 app.devin.ai 的额度和订阅地址发送只读 GET。")
        ]
        case .go: [String(localized: "在 OpenCode Go 官方控制台获取本账户的 Go API key。"), String(localized: "粘贴后连接，查看 5 小时、周和月窗口。")]
        case .glmCN: [String(localized: "从 BigModel 国内个人账户获取 API key。"), String(localized: "连接后从 open.bigmodel.cn 读取当前套餐窗口。")]
        case .glmGlobal: [String(localized: "从 Z.ai 国际个人账户获取 API key。"), String(localized: "连接后从 api.z.ai 读取当前套餐窗口。")]
        case .deepSeek: [String(localized: "在 DeepSeek 官方控制台获取 API key。"), String(localized: "连接后从 api.deepseek.com 读取原币余额。")]
        }
    }
    private var validation: String? {
        if key.isEmpty { return nil }
        guard (try? QuotaClient.normalizedKey(key, for: provider)) != nil else { return provider == .geminiWeb ? String(localized: "请输入单行 Cookie。") : String(localized: "请输入纯密钥，Devin 也可粘贴一整行 Authorization: Bearer …。") }
        if provider == .devin, org.range(of: #"^org[-_][A-Za-z0-9_-]+$"#, options: .regularExpression) == nil { return String(localized: "请输入 org- 或 org_ 开头的内部组织 ID。") }
        return nil
    }
    var body: some View {
        SheetScaffold(title: String(localized: "连接 \(provider.label)"), subtitle: center.status[provider] ?? String(localized: "只读查询，可随时停用。")) {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(Array(steps.enumerated()), id: \.offset) { i, text in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text("\(i+1)").font(Theme.small.bold()).foregroundStyle(Theme.accent)
                        Text(text).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            if provider == .geminiWeb {
                Link("Gemini Apps · Usage", destination: URL(string: "https://gemini.google.com/usage")!)
                if center.hasStoredConfiguration(provider) { Toggle("沿用当前账户的额度历史", isOn: $sameAccount) }
            }
            if provider == .devin { TextField("组织 ID", text: $org).themedField() }
            SecureField(provider == .geminiWeb ? "Cookie" : provider == .devin ? String(localized: "Authorization 行或 Bearer 值") : String(localized: "账户 API key"), text: $key).themedField()
            if let problem = validation ?? issue { Text(problem).foregroundStyle(Theme.danger).font(Theme.label) }
            if center.vaultNeedsReset || unreadable {
                Button("重置无法解密的凭据库…", role: .destructive) { confirmReset = true }.buttonStyle(DashboardButton(destructive: true))
            }
            if center.demoState != nil { Text("演示模式使用合成快照，已关闭账户连接。").font(Theme.label).foregroundStyle(Theme.muted) }
        } actions: {
            if center.enabled.contains(provider) {
                Button("停用") { center.setEnabled(false, provider); dismiss() }
            } else if center.hasStoredConfiguration(provider) {
                Button("恢复查询") { center.setEnabled(true, provider); center.refresh(provider); dismiss() }
            }
            if center.hasStoredConfiguration(provider) {
                Button("移除凭据", role: .destructive) {
                    updateCredential { try await center.forget(provider) }
                }.buttonStyle(DashboardButton(destructive: true))
            }
            Spacer()
            Button("关闭") { dismiss() }.keyboardShortcut(.cancelAction)
            Button("连接并查询") {
                updateCredential { try await center.configure(provider, key: key, org: org, sameAccount: sameAccount) }
            }.buttonStyle(DashboardButton(prominent: true)).disabled(key.isEmpty || validation != nil || center.demoState != nil)
        }
        .frame(width: 510)
        .disabled(saving).interactiveDismissDisabled(saving)
        .alert(String(localized: "重置全部手动配置的账户凭据？"), isPresented: $confirmReset) {
            Button("取消", role: .cancel) {}
            Button("保留旧库并重置", role: .destructive) {
                Task {
                    saving = true
                    defer { saving = false }
                    do {
                        let backup = try await center.resetUnreadableCredentials()
                        unreadable = false
                        issue = String(localized: "已保留 ") + backup.lastPathComponent + String(localized: "。请重新填写各账户凭据。")
                    } catch { issue = String(localized: "重置未完成。请检查凭据目录权限，或重新读取当前账户。") }
                }
            }
        } message: {
            Text("旧加密文件将保留在原目录。新凭据库为空，所有手动配置的账户都需要重新连接。")
        }
    }

    private func updateCredential(_ action: @escaping @MainActor () async throws -> Void) {
        guard !saving else { return }
        saving = true
        Task {
            defer { saving = false }
            do { try await action(); key = ""; dismiss() }
            catch CredentialRecoveryError.cannotDecrypt { unreadable = true; issue = String(localized: "凭据库无法解密，需要重新填写凭据。") }
            catch { issue = String(localized: "无法更改连接设置，请核对输入并检查本机凭据库或旧凭据迁移权限。") }
        }
    }
}
