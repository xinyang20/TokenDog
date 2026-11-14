import Foundation
import TokenDogCore

enum DemoMode {
    enum State: String { case ready, empty, loading, failed }
    static var isEnabled: Bool { ProcessInfo.processInfo.arguments.contains("-TokenDogDemo") }
    static var state: State {
        let args = ProcessInfo.processInfo.arguments
        guard isEnabled, let i = args.firstIndex(of: "-TokenDogDemoState"), args.indices.contains(i + 1) else { return .ready }
        return State(rawValue: args[i + 1]) ?? .ready
    }
    static let folder = FileManager.default.temporaryDirectory.appending(path: "TokenDogDemo-\(ProcessInfo.processInfo.processIdentifier)")
    @MainActor static let defaults: UserDefaults = {
        let defaults: UserDefaults = isEnabled || ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
            ? UserDefaults(suiteName: "TokenDog.demonstration.\(ProcessInfo.processInfo.processIdentifier)")! : .standard
        AppLanguage.migrateSettings(in: defaults)
        return defaults
    }()

    static func populate(at url: URL, now: Date = .now) throws {
        let ledger = try UsageLedger(url: url)
        guard state == .ready else { return }
        let calendar = Calendar.current
        let demoRates = (0..<13).compactMap { index -> MonthlyRate? in
            guard let first = calendar.dateInterval(of: .month, for: now)?.start,
                  let date = calendar.date(byAdding: .month, value: -index, to: first),
                  let previous = calendar.date(byAdding: .day, value: -1, to: date) else { return nil }
            let month = ExchangeRates.month(previous)
            return MonthlyRate(month: ExchangeRates.month(date), rate: 6.8 + Double(index % 4) / 20, days: 21,
                               first: month + "-02", last: month + "-28", source: URL(string: "tokendog://demo/rates")!,
                               fetched: now, backfilled: index > 0)
        }
        try ledger.saveRates(demoRates)
        let projects = ["TokenDog", "Atlas", String(localized: "星图实验室"), String(localized: "设计系统"), "Northwind"]
        let topics = [
            [String(localized: "复核新增会话的计数"), String(localized: "查看本周模型费用"), String(localized: "给价目更新添加历史记录")],
            [String(localized: "为索引增加回归样例"), String(localized: "排查查询变慢的原因"), String(localized: "验证并发读取")],
            [String(localized: "整理观测数据的单位"), String(localized: "标出缺失的采样时段"), String(localized: "比较两次实验记录")],
            [String(localized: "检查深色模式下的文字"), String(localized: "调整表格的列宽"), String(localized: "核对按钮的键盘操作")],
            [String(localized: "汇总本周订单"), String(localized: "分析退货记录"), String(localized: "校验月度报表")],
        ]
        let tools: [(source: SourceKind, model: String, provider: String)] = [
            (.codex, "gpt-5.6-sol", "openai"), (.dsh, "deepseek-flash", "deepseek"),
            (.zcode, "glm-5.3", "account:bigmodel-individual-coding-plan"),
            (.openCode, "实验模型", "opencode-go"), (.codex, "gpt-6.1-sol", "openai"),
            (.cursor, "composer-2", "cursor"), (.devinCLI, "swe", "devin"), (.devinDesktop, "swe", "devin"),
        ]
        var events: [UsageEvent] = [], sessions: [SessionMetadata] = []
        for day in 0..<365 {
            if day % 11 == 8 || (day > 210 && day % 3 == 0) { continue }
            for number in 0..<(day == 0 ? 3 : 1 + (day * 7) % 5) {
                let n = day + number
                let (source, model, provider) = tools[(day + 2 * number) % tools.count]
                let projectIndex = (day * 3 + number) % projects.count
                let project = projects[projectIndex]
                let time = now.addingTimeInterval(-Double(day * 86_400 + number * (day == 0 ? 120 : 3_600) + 20))
                let id = "demo-\(day)-\(number)"
                let title = topics[projectIndex][(day / projects.count + number) % topics[projectIndex].count]
                sessions.append(SessionMetadata(source: source, id: id, title: title,
                    project: project, projectName: project, directory: "/demo/\(project)", startedAt: time.addingTimeInterval(-420), updatedAt: time,
                    model: model, gitBranch: "main"))
                if source == .codex && n.isMultiple(of: 5) {
                    let child = id + "/review", stamp = time.addingTimeInterval(-15)
                    sessions.append(SessionMetadata(source: source, id: child, title: String(localized: "核对修改与测试结果"),
                        project: project, projectName: project, directory: "/demo/\(project)", startedAt: stamp,
                        updatedAt: stamp, parentID: id, role: "guardian_review", model: "codex-auto-review"))
                    events.append(UsageEvent(id: child + "/1", source: source, sessionID: child, project: project,
                        model: "codex-auto-review", provider: provider, timestamp: stamp, input: 520, output: 94, cacheRead: 60))
                }
                for turn in 0..<(2 + (n % 7)) {
                    let requestID = "\(id)/\(turn)"
                    // Synthetic cache lane and native request ID, as expected by Cursor reconciliation.
                    let observedID = source == .cursor ? "cache:ZGVtbw==:" + Data(requestID.utf8).base64EncodedString() + ":" : requestID
                    events.append(UsageEvent(id: observedID, source: source, sessionID: id, project: project,
                        model: model, provider: provider,
                        timestamp: time.addingTimeInterval(Double(-turn * 60)), input: (230 + n % 37) * (turn + 1),
                        output: 240 + n % 116, cacheRead: n % 6 * 950, cacheWrite: 0, reasoning: 12 + n % 37, durationMS: Double(2200 + n % 97 * 19),
                        firstTokenMS: Double(160 + n % 191),
                        contextTokens: [.codex, .dsh].contains(source) ? (230 + n % 37) * (turn + 1) + n % 6 * 950 + 240 + n % 116 : nil,
                        contextWindow: [.codex, .dsh].contains(source) ? 32_768 : nil))
                }
            }
        }
        let observed = now.addingTimeInterval(-600)
        let started = observed.addingTimeInterval(-240)
        sessions.append(SessionMetadata(source: .droid, id: "demo-factory", title: String(localized: "核对 Factory 会话累计用量"),
            project: "TokenDog", projectName: "TokenDog", startedAt: started, updatedAt: observed))
        events.append(UsageEvent(id: "demo-factory/snapshot/1", source: .droid, sessionID: "demo-factory", project: "TokenDog",
            timestamp: observed, input: 1100, output: 400, cacheRead: 0, cacheWrite: 0, reasoning: 0, reportedTotal: 1500,
            factoryCredits: 0.75, observationStart: started, observationEnd: observed))
        sessions.append(SessionMetadata(source: .claude, id: "demo-claude", title: String(localized: "核对 Claude Code 缓存写入"),
            project: "TokenDog", projectName: "TokenDog", directory: "/demo/TokenDog", startedAt: started, updatedAt: observed, gitBranch: "main"))
        for turn in 0..<3 {
            events.append(UsageEvent(id: "demo-claude/\(turn)", source: .claude, sessionID: "demo-claude", project: "TokenDog",
                model: "claude-opus-5", provider: "anthropic", timestamp: observed.addingTimeInterval(Double(turn * 40)),
                input: 6 + turn, output: 380 + turn * 45, cacheRead: 18_000 + turn * 900, cacheWrite: 900,
                contextTokens: 18_906 + turn * 901, cacheWrite1h: turn == 0 ? 900 : 0))
        }
        try ledger.upsert(events)
        for source in SourceKind.allCases {
            let subset = sessions.filter { $0.source == source }
            if !subset.isEmpty { try ledger.syncSessions(subset, source: source) }
        }
    }
}
