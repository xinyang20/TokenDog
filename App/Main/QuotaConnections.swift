import SwiftUI
import TokenDogCore

struct QuotaConnections: View {
    @ObservedObject var center: QuotaCenter
    @State private var selected: QuotaProvider?
    @State private var manualFactory = false
    var body: some View {
        VStack(alignment: .leading, spacing: Theme.spacing) {
            PageHeading(title: "联网额度", subtitle: "手动填写的凭据保存在本机加密凭据库，每个平台可独立关闭。")
            ForEach(["codex", "cursor"], id: \.self) { key in
                Card {
                    HStack {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(key == "codex" ? "Codex 账户" : "Cursor 账户").font(Theme.heading)
                            Text(key == "codex" ? "通过本机 codex app-server 读取当前限额" : "首次取得的访问令牌保存在本机加密凭据库，失效后重新读取 Cursor 登录")
                                .font(Theme.label).foregroundStyle(Theme.muted)
                        }
                        Spacer()
                        Toggle("自动读取", isOn: Binding(get: { center.desktopEnabled.contains(key) },
                                                       set: { center.setDesktopEnabled(key, $0) }))
                            .toggleStyle(.switch).disabled(center.demoState != nil)
                    }
                }
            }
            ForEach(QuotaProvider.allCases, id: \.self) { provider in
                Card {
                    HStack {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(provider.label).font(Theme.heading)
                            Text(center.status[provider] ?? (center.enabled.contains(provider) ? "已连接" : "未启用")).font(Theme.label).foregroundStyle(Theme.muted)
                        }
                        Spacer()
                        if provider == .factory { Button("手动记录") { manualFactory = true } }
                        Button(center.enabled.contains(provider) ? "管理" : "连接") { selected = provider }
                    }
                }
            }
        }.sheet(item: $selected) { QuotaConnectionSheet(provider: $0, center: center) }
        .sheet(isPresented: $manualFactory) { OfficialWindowEntry(center: center, plan: .factory) }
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
    @State private var unreadable = false
    @State private var confirmReset = false
    private var steps: [String] {
        switch provider {
        case .factory: ["在 Factory 账户的 API Keys 页面创建个人 Key。", "仅向 api.factory.ai 查询额度、账期和账户。也可从 /limits 手动录入窗口。"]
        case .devin: [
            "登录 Devin 官网，选择组织，进入 Settings → Usage & limits。",
            "在浏览器开发者工具的 Network 中找到成功的 billing/quota/usage 请求。",
            "从该请求复制 Authorization 的 Bearer 和 x-cog-org-id，分别粘贴到下方。",
            "点击连接。TokenDog 仅向 app.devin.ai 的额度和订阅地址发送只读 GET。"
        ]
        case .go: ["在 OpenCode Go 官方控制台获取本账户的 Go API key。", "粘贴后连接，查看 5 小时、周和月窗口。"]
        case .glmCN: ["从 BigModel 国内个人账户获取 API key。", "连接后从 open.bigmodel.cn 读取当前套餐窗口。"]
        case .glmGlobal: ["从 Z.ai 国际个人账户获取 API key。", "连接后从 api.z.ai 读取当前套餐窗口。"]
        case .deepSeek: ["在 DeepSeek 官方控制台获取 API key。", "连接后从 api.deepseek.com 读取原币余额。"]
        }
    }
    private var validation: String? {
        if key.isEmpty { return nil }
        guard (try? QuotaClient.normalizedKey(key, for: provider)) != nil else { return "请输入纯密钥，Devin 也可粘贴一整行 Authorization: Bearer …。" }
        if provider == .devin, org.range(of: #"^org[-_][A-Za-z0-9_-]+$"#, options: .regularExpression) == nil { return "请输入 org- 或 org_ 开头的内部组织 ID。" }
        return nil
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            PageHeading(title: "连接 " + provider.label, subtitle: center.status[provider] ?? "只读查询，可随时停用。")
            ForEach(Array(steps.enumerated()), id: \.offset) { i, text in
                HStack(alignment: .top) { Text("\(i+1)").font(Theme.small.bold()).foregroundStyle(Theme.accent); Text(text) }
            }
            if provider == .devin { TextField("组织 ID", text: $org) }
            SecureField(provider == .devin ? "Authorization 行或 Bearer 值" : "账户 API key", text: $key)
            if let problem = validation ?? issue { Text(problem).foregroundStyle(Theme.danger).font(Theme.label) }
            if center.vaultNeedsReset || unreadable {
                Button("重置无法解密的凭据库…", role: .destructive) { confirmReset = true }
            }
            if center.demoState != nil { Text("演示模式使用合成快照，已关闭账户连接。").font(Theme.label) }
            HStack {
                if center.enabled.contains(provider) {
                    Button("停用") { center.setEnabled(false, provider); dismiss() }
                } else if center.hasStoredConfiguration(provider) {
                    Button("恢复查询") { center.setEnabled(true, provider); center.refresh(provider); dismiss() }
                }
                if center.hasStoredConfiguration(provider) {
                    Button("移除凭据", role: .destructive) {
                        updateCredential { try await center.forget(provider) }
                    }
                }
                Spacer(); Button("关闭") { dismiss() }
                Button("连接并查询") {
                    updateCredential { try await center.configure(provider, key: key, org: org) }
                }.buttonStyle(.borderedProminent).disabled(key.isEmpty || validation != nil || center.demoState != nil)
            }
        }.textFieldStyle(.roundedBorder).padding(24).frame(width: 510).tint(Theme.accent)
            .disabled(saving).interactiveDismissDisabled(saving)
            .alert("重置全部手动配置的账户凭据？", isPresented: $confirmReset) {
                Button("取消", role: .cancel) {}
                Button("保留旧库并重置", role: .destructive) {
                    Task {
                        saving = true
                        defer { saving = false }
                        do {
                            let backup = try await center.resetUnreadableCredentials()
                            unreadable = false
                            issue = "已保留 " + backup.lastPathComponent + "。请重新填写各账户凭据。"
                        } catch { issue = "重置未完成。请检查凭据目录权限，或重新读取当前账户。" }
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
            catch CredentialRecoveryError.cannotDecrypt { unreadable = true; issue = "凭据库无法解密，需要重新填写凭据。" }
            catch { issue = "无法更改连接设置，请核对输入并检查本机凭据库或旧凭据迁移权限。" }
        }
    }
}
