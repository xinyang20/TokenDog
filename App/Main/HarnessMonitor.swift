import AppKit
import Darwin
import TokenDogCore

/// Process names only confirm that a client is open. Rates and task states are supplied by the selected metering source.
@MainActor
final class HarnessMonitor: ObservableObject {
    struct Display: Equatable {
        let headline: String
        let detail: String
        let compactValue: String
        var measuredRate: Double? = nil
        var active = false
        static let idle = Self(headline: String(localized: "暂无活动"), detail: String(localized: "等待已启用工具的活动"), compactValue: String(localized: "待机"))
    }
    @Published private(set) var display = Display.idle
    @Published private(set) var menuRates: [SourceKind: MenuOutputRates.Rate] = [:]
    private var metering: MenuOutputRates?
    private var menuRateSources: Set<SourceKind> = []
    private var enabled: Set<SourceKind> = []
    private var running: Set<SourceKind> = []
    private var samples: [SourceKind: [String: HarnessActivity]] = [:]
    private var exits: [pid_t: DispatchSourceProcess] = [:]
    private var processChange: Task<Void, Never>?
    private var cursorRead: Task<Void, Never>?
    private var expiry: Task<Void, Never>?
    private var workspaceObservers: [NSObjectProtocol] = []
    private var watching = false
    private var demo = false

    func configure(watching: Bool, sources: Set<SourceKind>, menuRateSources: Set<SourceKind> = [], demo: Bool = false) {
        if self.watching == watching && sources == enabled && self.menuRateSources == menuRateSources && self.demo == demo { return }
        let removed = self.menuRateSources.subtracting(menuRateSources)
        if removed.contains(.cursor) { cursorRead?.cancel() }
        for source in removed { metering?.discard(source) }
        self.menuRateSources = menuRateSources
        self.enabled = sources
        self.demo = demo
        samples = samples.filter { sources.contains($0.key) }
        self.watching = watching
        if !watching || demo {
            for entry in workspaceObservers { NSWorkspace.shared.notificationCenter.removeObserver(entry) }
            workspaceObservers.removeAll()
            exits.values.forEach { $0.cancel() }
            exits = [:]
            expiry?.cancel()
            processChange?.cancel()
            samples.removeAll()
            metering = nil
            menuRates = demo && watching && menuRateSources.contains(.dsh) ? [.dsh: .init(value: 48, date: .now)] : [:]
            running = []
            display = demo && watching
                ? Display(headline: String(localized: "DeepSeek Harness · 活动中"), detail: String(localized: "最近请求 48 tok/s · 演示"), compactValue: "48 tok/s", measuredRate: 48, active: true)
                : .idle
            return
        }
        if menuRateSources.isEmpty { metering = nil }
        else if metering == nil { metering = MenuOutputRates() }
        if workspaceObservers.isEmpty {
            let center = NSWorkspace.shared.notificationCenter
            for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification,
                         NSWorkspace.didWakeNotification, NSWorkspace.didActivateApplicationNotification] {
                workspaceObservers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                    Task { @MainActor in self?.refreshProcesses() }
                })
            }
        }
        refreshProcesses()
    }

    func discard(_ kind: SourceKind) {
        metering?.discard(kind)
        samples.removeValue(forKey: kind)
        present()
    }

    func receive(_ values: [String: HarnessActivity], source: SourceKind,
                 output: [String: [HarnessActivity.OutputReading]] = [:], boundaries: [String: Date] = [:]) {
        guard watching, !demo, enabled.contains(source) else { return }
        if menuRateSources.contains(source) { metering?.receive(source: source, output: output, boundaries: boundaries, now: .now) }
        for (id, value) in values where (samples[source]?[id]?.observedAt ?? .distantPast) <= value.observedAt {
            samples[source, default: [:]][id] = value
        }
        refreshProcesses()
    }

    func reloadCursorOutput(from service: TokenDogService?) {
        guard menuRateSources.contains(.cursor), watching, !demo else { return }
        cursorRead?.cancel()
        guard let service else {
            metering?.discard(.cursor)
            if menuRates[.cursor] != nil { present() }
            return
        }
        cursorRead = Task { [weak self] in
            let output = (try? await service.recentCursorOutput()) ?? [:]
            guard !Task.isCancelled, let self, watching, !demo, menuRateSources.contains(.cursor) else { return }
            metering?.replaceCursor(with: output, now: .now)
            present()
        }
    }

    func refreshProcesses() {
        guard watching, !demo else { return }
        let found = Self.processes(in: enabled)
        let next = Set(found.values.compactMap(\.source))
        for kind in running.subtracting(next) {
            samples.removeValue(forKey: kind)
            metering?.discard(kind)
        }
        running = next
        for pid in Array(exits.keys) where found[pid] == nil {
            exits.removeValue(forKey: pid)?.cancel()
        }
        for (pid, process) in found where exits[pid] == nil {
            let source = DispatchSource.makeProcessSource(identifier: pid, eventMask: process.observesForks ? [.fork, .exit] : .exit, queue: .main)
            source.setEventHandler { [weak self] in
                Task { @MainActor in self?.scheduleProcessCheck() }
            }
            exits[pid] = source
            source.resume()
        }
        present()
    }

    // A terminal shell forks before the CLI has exec'd. Coalesce these notifications
    // and allow exec to finish. Idle shells do not generate polling work.
    private func scheduleProcessCheck() {
        guard watching, processChange == nil else { return }
        processChange = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(250))
            guard let self else { return }
            processChange = nil
            if !Task.isCancelled { refreshProcesses() }
        }
    }

    static func resolve(samples: [HarnessActivity], running: Set<SourceKind>, at now: Date) -> Display {
        let recent = samples.filter {
            let age = now.timeIntervalSince($0.observedAt)
            return age >= 0 && age < 45 && $0.phase != .ended
        }
        if let current = recent.max(by: { $0.observedAt < $1.observedAt }) {
            if current.phase == .running {
                return Display(headline: String(localized: "\(current.source.label) · 任务进行中"), detail: String(localized: "等待本轮输出计量"), compactValue: String(localized: "运行中"), active: true)
            }
            let speed = current.speed.map { ShortFormat.speed($0) }
            if let throughput = current.recentThroughput {
                let pace = ShortFormat.speed(throughput)
                return Display(headline: String(localized: "\(current.source.label) · 刚更新用量"), detail: String(localized: "近期输出吞吐 \(pace)"),
                               compactValue: pace, measuredRate: throughput, active: true)
            }
            return Display(headline: String(localized: "\(current.source.label) · 刚更新用量"),
                           detail: speed.map { String(localized: "最近请求 \($0)") } ?? String(localized: "来源尚未报告请求速度"),
                           compactValue: speed ?? String(localized: "有活动"), measuredRate: current.speed, active: true)
        }
        if let openTurn = samples.filter({ $0.phase == .running && running.contains($0.source) && $0.observedAt <= now })
            .max(by: { $0.observedAt < $1.observedAt }) {
            return Display(headline: String(localized: "\(openTurn.source.label) · 等待任务更新"), detail: String(localized: "已收到任务开始记录，尚无结束或输出记录"), compactValue: String(localized: "等待更新"))
        }
        if !running.isEmpty {
            let names = SourceKind.tools.filter { !running.isDisjoint(with: $0.toolSources) }.map(\.label).joined(separator: "、")
            return Display(headline: String(localized: "\(names) · 已打开"), detail: String(localized: "等待新的任务或计量记录"), compactValue: String(localized: "已打开"))
        }
        return .idle
    }

    private func present() {
        guard !demo else { return }
        let now = Date.now
        for kind in Array(samples.keys) {
            samples[kind] = samples[kind]?.filter {
                now.timeIntervalSince($0.value.observedAt) < 45 || ($0.value.phase == .running && running.contains(kind))
            }
        }
        let all = samples.values.flatMap(\.values)
        metering?.prune(at: now)
        let rates = metering?.latestBySource() ?? [:]
        if rates != menuRates { menuRates = rates }
        let next = Self.resolve(samples: all, running: running, at: now)
        if next != display { display = next }
        expiry?.cancel()
        let islandExpiry = all.map { $0.observedAt.addingTimeInterval(45) }.filter { $0 > now }.min()
        if let deadline = [islandExpiry, metering?.nextExpiry].compactMap({ $0 }).min() {
            let delay = max(0.02, deadline.timeIntervalSince(now))
            expiry = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(delay)) } catch { return }
                self?.present()
            }
        }
    }

    private struct ProcessWatch {
        let source: SourceKind?
        var observesForks: Bool { source == nil }
    }

    private static func processes(in enabled: Set<SourceKind>) -> [pid_t: ProcessWatch] {
        guard !enabled.isEmpty else { return [:] }
        let names: [String: SourceKind] = [
            "codex": .codex, "ChatGPT": .codex, "Codex": .codex, "dsh": .dsh, "dsh-tui": .dsh,
            "DSH": .dsh, "DeepSeek": .dsh, "opencode": .openCode, "OpenCode": .openCode,
            "devin": .devinCLI, "Devin": .devinDesktop, "Cursor": .cursor, "cursor-agent": .cursor,
            "ZCode": .zcode, "zcode": .zcode, "droid": .droid, "Factory": .droid,
            "claude": .claude, "Claude": .claude,
        ]
        let applications: [String: SourceKind] = [
            "com.electron.factory": .droid, "com.anthropic.claudefordesktop": .claude,
            "com.openai.codex": .codex, "com.deepseek.dsh": .dsh, "ai.opencode.desktop": .openCode,
            "com.exafunction.windsurf": .devinDesktop, "com.todesktop.230313mzl4w4u92": .cursor, "dev.zcode.app": .zcode,
        ]
        var found = [pid_t: ProcessWatch]()
        for app in NSWorkspace.shared.runningApplications {
            if let bundle = app.bundleIdentifier, let kind = applications[bundle], enabled.contains(kind) {
                found[app.processIdentifier] = ProcessWatch(source: kind)
            }
        }
        // KERN_PROC_UID returns short executable names and parent IDs, without arguments or environment.
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_UID, Int32(getuid())]
        var length = 0
        guard sysctl(&mib, 4, nil, &length, nil, 0) == 0 else { return found }
        var rows = [kinfo_proc](repeating: kinfo_proc(), count: length / MemoryLayout<kinfo_proc>.stride + 32)
        length = rows.count * MemoryLayout<kinfo_proc>.stride
        guard rows.withUnsafeMutableBytes({ sysctl(&mib, 4, $0.baseAddress, &length, nil, 0) }) == 0 else { return found }
        for var row in rows.prefix(length / MemoryLayout<kinfo_proc>.stride) where row.kp_eproc.e_ppid != getpid() {
            let name = withUnsafeBytes(of: &row.kp_proc.p_comm) { String(decoding: $0.prefix(while: { $0 != 0 }), as: UTF8.self) }
            if let kind = names[name], enabled.contains(kind) { found[row.kp_proc.p_pid] = ProcessWatch(source: kind) }
            else if row.kp_eproc.e_tdev != -1, ["zsh","bash","fish","sh","nu","tcsh"].contains(name) {
                found[row.kp_proc.p_pid] = ProcessWatch(source: nil)
            }
        }
        return found
    }
}
