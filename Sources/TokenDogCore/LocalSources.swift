import Foundation

public enum SourceLocator {
    public static func defaults(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> [LocalSource] {
        let environment = ProcessInfo.processInfo.environment
        let data = environment["XDG_DATA_HOME"].map { URL(fileURLWithPath: $0) } ?? home.appending(path: ".local/share")
        let locations: [SourceKind: URL] = [
            .antigravity: home.appending(path: ".gemini"),
            .claude: environment["CLAUDE_CONFIG_DIR"].map { URL(fileURLWithPath: $0) } ?? home.appending(path: ".claude"),
            .droid: environment["FACTORY_HOME_OVERRIDE"].map { URL(fileURLWithPath: $0) } ?? home.appending(path: ".factory"),
            .codex: environment["CODEX_HOME"].map { URL(fileURLWithPath: $0) } ?? home.appending(path: ".codex"),
            .dsh: home.appending(path: ".dsh/sessions"),
            .openCode: environment["OPENCODE_DB"].map { URL(fileURLWithPath: $0) } ?? data.appending(path: "opencode"),
            .zcode: home.appending(path: ".zcode/cli/db/db.sqlite"),
            .devinCLI: data.appending(path: "devin/cli/sessions.db"),
            .devinDesktop: home.appending(path: "Library/Application Support/Devin/User/acp-events"),
            .cursor: home.appending(path: ".config/tokscale/cursor-cache")
        ]
        return SourceKind.allCases.compactMap { kind in locations[kind].map { LocalSource(kind: kind, url: $0) } }
    }

    static func codexStateVersion(_ file: URL) -> Int? {
        let name = file.deletingPathExtension().lastPathComponent
        guard file.pathExtension == "sqlite" else { return nil }
        if name == "state" { return 0 }
        return name.hasPrefix("state_") ? Int(name.dropFirst(6)) : nil
    }

    static func codexStateFile(in home:URL) throws -> URL? {
        try FileManager.default.contentsOfDirectory(at:home, includingPropertiesForKeys:[.isRegularFileKey,.isSymbolicLinkKey])
            .filter { url in
                guard codexStateVersion(url) != nil else { return false }
                let values = try url.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey])
                return values.isRegularFile == true && values.isSymbolicLink != true
            }.max { (codexStateVersion($0) ?? 0) < (codexStateVersion($1) ?? 0) }
    }

    static func accepts(_ file: URL, kind: SourceKind) -> Bool {
        let name = file.lastPathComponent
        switch kind {
        case .codex:
            return codexStateVersion(file) != nil || (name.hasPrefix("rollout-") && [".jsonl", ".jsonl.zst", ".jsonl.zstd"].contains(where: name.hasSuffix))
        case .dsh:
            return ["session", "session.v3", "session.v4"].contains { stem in
                [".jsonl", ".jsonl.zst", ".jsonl.zstd"].contains { name == stem + $0 }
            }
        case .antigravity: return file.pathExtension == "db" && UUID(uuidString: file.deletingPathExtension().lastPathComponent) != nil
        case .droid: return name.hasSuffix(".settings.json")
        case .claude: return file.pathExtension == "jsonl" || name == ClaudeStatsCache.fileName
        case .devinDesktop: return name.hasSuffix(".ndjson")
        case .cursor: return (name.hasPrefix("usage") && name.hasSuffix(".json")) || name.hasSuffix(".csv")
        case .devinCLI: return name == "sessions.db"
        case .openCode: return ["sqlite", "db", "sqlite3"].contains(file.pathExtension) ||
                ((name.hasPrefix("msg_") || name.hasPrefix("ses_")) && file.pathExtension == "json")
        case .zcode: return ["sqlite", "db", "sqlite3"].contains(file.pathExtension)
        }
    }
}

// An open rollout may grow without a file event. Remember only file metadata
// from authorized scans. All reads still go through changedFiles and refresh.
private struct RolloutVersion: Equatable {
    let inode: ino_t
    let bytes: off_t
    let seconds: Int
    let nanos: Int

    init?(_ url: URL) {
        var info = stat()
        guard lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return nil }
        inode = info.st_ino
        bytes = info.st_size
        seconds = info.st_mtimespec.tv_sec
        nanos = info.st_mtimespec.tv_nsec
    }
}

public actor TokenDogService {
    private var codexRoot: URL?
    private var rollouts: [URL: RolloutVersion] = [:]
    private var nextColdCheck = ContinuousClock.now

    public func changedCodexRollouts(in root: URL) -> Set<URL> {
        guard codexRoot == root else { return [] }
        let includeCold = ContinuousClock.now >= nextColdCheck
        if includeCold { nextColdCheck = .now.advanced(by: .seconds(30)) }
        let recent = Int(Date.now.timeIntervalSince1970) - 900
        var changed = Set<URL>()
        for (file, version) in rollouts where includeCold || version.seconds >= recent {
            if Task.isCancelled { return [] }
            if let current = RolloutVersion(file), current != version { changed.insert(file) }
        }
        return changed
    }

    let ledger: UsageLedger
    let queryWorker: LedgerQueryWorker

    public init(databaseURL: URL) throws {
        self.ledger = try UsageLedger(url: databaseURL)
        queryWorker = LedgerQueryWorker(ledger)
    }

    public func refresh(_ source: LocalSource, changedFiles: Set<URL>? = nil, collectMenuOutput: Bool = false) throws -> ScanReport {
        var report = ScanReport()
        // Cursor's menu throughput uses reconciled ledger rows instead of individual files.
        let collectOutput = collectMenuOutput && source.kind != .cursor
        let targeted = try changedFiles.flatMap { try SourceLocator.changedFiles($0, for:source) }
        let previous = targeted == nil ? try ledger.knownFileKeys(for:source.kind) : []
        let files: [URL]
        do {
            if let targeted, source.kind == .droid, !targeted.isEmpty {
                // A notification for one copy must also check its siblings before accepting a new baseline.
                let ids = Set(targeted.map(DroidFiles.id))
                files = try SourceLocator.files(for: source).filter { ids.contains(DroidFiles.id($0)) }
            } else if let targeted, source.kind == .openCode, targeted.contains(where:{ $0.pathExtension == "json" }) {
                let known = try ledger.knownFileKeys(for:.openCode).map { URL(fileURLWithPath:String($0.dropFirst(SourceKind.openCode.rawValue.count + 1))) }
                let databaseCandidates = Set(known.filter { $0.pathExtension == "db" })
                let databases = try SourceLocator.changedFiles(databaseCandidates, for: source) ?? []
                files = targeted.filter { $0.pathExtension == "json" } + Set(targeted.filter { $0.pathExtension != "json" } + databases).sorted { $0.path < $1.path }
            } else { files = try targeted ?? SourceLocator.files(for:source) }
        }
        catch {
            if !previous.isEmpty, error as? ImportError == .noSource || (error as NSError).code == NSFileNoSuchFileError || (error as NSError).code == NSFileReadNoSuchFileError {
                report.missingPreviouslySeen = previous.count
                return report
            }
            throw error
        }
        if source.kind == .codex, targeted == nil || codexRoot != source.url {
            codexRoot = source.url
            rollouts.removeAll(keepingCapacity: true)
        }
        let current = Set(files.map { source.kind.rawValue + ":" + $0.path })
        report.missingPreviouslySeen = previous.filter { !current.contains($0) }.count
        let conflictingCopies = source.kind == .droid ? try DroidMeter.conflictingCopies(files) : []
        var droidIndex: (stamp: String, entries: [String: LogFields])?
        var legacyOpenCodeChanged = false
        for file in files {
            try Task.checkCancellation()
            do {
                let key = source.kind.rawValue + ":" + file.path
                if conflictingCopies.contains(file) {
                    try ledger.markDroidConflict(file, fileKey: key)
                    report.counterConflicts += 1
                    continue
                }
                func indexReceipt() throws -> String {
                    try DroidFiles.indexURLs(for: source).map { $0.lastPathComponent + ":" + (try Self.stamp($0, source: .droid)) }.joined(separator: "|")
                }
                func stamp() throws -> String {
                    let base = try Self.stamp(file, source: source.kind)
                    guard source.kind == .droid else { return base }
                    let log = try DroidFiles.transcript(file, source: source).map { try Self.stamp($0, source: .droid) }
                    return try ["droid-v3", base, indexReceipt(), log ?? ""].joined(separator: "|")
                }
                // Track the attempted version even if the writer has only flushed part
                // of a line. The next append must retry it without waiting for a sweep.
                if source.kind == .codex, SourceLocator.codexStateVersion(file) == nil {
                    rollouts[file] = RolloutVersion(file)
                }
                let before = try stamp()
                // A file may be selected directly and later under a containing directory.
                // Usage stays deduplicated, but each selected scope needs its own quota observations.
                let receipt = before.hasPrefix("quota-v6:")
                    ? before + "|" + source.url.resolvingSymlinksInPath().standardizedFileURL.path + "|lineage1" : before
                let previousStamp = try ledger.stamp(for: key)
                let reapplyDatabase = source.kind == .openCode && file.pathExtension == "db" && legacyOpenCodeChanged
                if !reapplyDatabase, previousStamp == receipt { report.filesSkipped += 1; continue }
                let events: [UsageEvent]
                var fileActivity: HarnessActivity?
                var latestQuota: CodexLocalQuotaSnapshot?
                var windows: [CodexQuotaWindow] = []
                var sessions: [SessionMetadata] = []
                switch source.kind {
                case .antigravity: (events, sessions) = try AntigravityReader.observation(file)
                case .droid:
                    let version = try indexReceipt()
                    if droidIndex?.stamp != version {
                        droidIndex = (version, DroidFiles.index(for: source))
                        guard try indexReceipt() == version else { throw ImportError.sourceChanged }
                    }
                    let observation = try DroidObservation(file: file, source: source, index: droidIndex?.entries ?? [:])
                    guard try stamp() == before else { throw ImportError.sourceChanged }
                    let outcome = try ledger.ingestDroid(observation, fileKey: key, stamp: receipt,
                        repairLegacyModels: previousStamp?.hasPrefix("v2:") == true)
                    report.imported += outcome.imported
                    if outcome.conflict { report.counterConflicts += 1 }
                    report.filesRead += 1
                    continue
                case .codex where SourceLocator.codexStateVersion(file) != nil:
                    events = []
                    sessions = try SessionMetadataReader.readDatabase(file,source:.codex)
                case .codex:
                    // The old file fingerprint proves these requests are already in the ledger.
                    if let previousStamp, receipt == previousStamp + "|lineage1" {
                        sessions = try LogReaders.codexLineage(file)
                        guard try Self.stamp(file, source: source.kind) == before else { throw ImportError.sourceChanged }
                        try ledger.updateCodexLineage(sessions, fileKey: key, stamp: receipt)
                        report.filesRead += 1
                        continue
                    }
                    let prior = previousStamp?.split(separator:"|",maxSplits:1).first.map(String.init)
                    let meterOnly = prior == before
                    (events, windows, latestQuota, fileActivity, sessions) = try LogReaders.readCodexWindows(file, quotasOnly: meterOnly)
                case .dsh: (events, sessions, fileActivity) = try LogReaders.readDSH(file)
                case .claude where file.lastPathComponent == ClaudeStatsCache.fileName:
                    let result = try ClaudeStatsCache.read(file, coveredDays: try ledger.claudeTranscriptDays())
                    (events, sessions) = (result.events, result.session.map { [$0] } ?? [])
                case .claude:
                    let result = try ClaudeCodeReader.read(file)
                    events = try ledger.claimClaudeEvents(result.events, startedAt: result.sessions.first?.startedAt)
                    (sessions, fileActivity) = (result.sessions, result.activity)
                case .openCode where file.pathExtension == "json" && file.lastPathComponent.hasPrefix("ses_"):
                    events = []
                    sessions = [try SessionMetadataReader.readLegacyOpenCode(file)]
                case .openCode where file.pathExtension == "json": events = try LegacyOpenCodeReader.read(file)
                case .devinCLI, .openCode, .zcode:
                    (events, sessions) = try SQLiteSourceSnapshot.read(file) { db in
                        (try DatabaseReaders.read(db, source:source.kind), try SessionMetadataReader.read(db, source:source.kind))
                    }
                case .cursor: events = try CursorReader.read(file)
                case .devinDesktop: events = try DesktopUsageReader.read(file)
                }
                try Task.checkCancellation()
                guard try Self.stamp(file, source:source.kind) == before else { throw ImportError.sourceChanged }
                let accepted = try ledger.upsert(events, fileKey:key, stamp:receipt, quotas:windows, sessions:sessions, sourceRoot: source.url, latestCodex:latestQuota)
                if source.kind == .openCode && file.pathExtension == "json" { legacyOpenCodeChanged = true }
                let now = Date.now
                let since = now.addingTimeInterval(-45)
                for sample in HarnessActivity.recentRequests(accepted, now: now, collectOutput: collectOutput) {
                    report.observed(sample, collectOutput: collectOutput)
                }
                if let fileActivity, fileActivity.observedAt <= now, fileActivity.observedAt >= since {
                    report.observed(fileActivity, collectOutput: collectOutput)
                }
                report.filesRead += 1
                report.imported += accepted.count
            } catch is CancellationError { throw CancellationError() }
            catch {
                report.filesFailed += 1
                if report.firstFailure == nil { report.firstFailure = error.localizedDescription }
            }
        }
        return report
    }

    /// Explicit diagnostics/export compatibility only. The UI uses hourly and paged queries.
    public func events(cursorUserDirectory: URL? = nil, preferredCursorCSV: URL? = nil, cursorCoverage: DateInterval? = nil) throws -> [UsageEvent] {
        if cursorUserDirectory != nil || preferredCursorCSV != nil || cursorCoverage != nil {
            try ledger.configureCursor(userDirectory: cursorUserDirectory, preferredCSV: preferredCursorCSV, coverage: cursorCoverage)
        }
        return try ledger.visibleEventsForDiagnostics()
    }
    public nonisolated func cursorReviewCount() async throws -> Int { try await queryWorker.perform { try $0.cursorPendingCount() } }
    public nonisolated func cursorPending() async -> [UsageEvent] { (try? await cursorPending(limit: 100,offset:0)) ?? [] }
    public nonisolated func codexLatestQuota(sourceRoot: URL) async throws -> CodexLocalQuotaSnapshot? {
        try await queryWorker.perform { try $0.codexLatestQuota(sourceRoot:sourceRoot) }
    }
    public nonisolated func codexQuotaWindows(sourceRoot: URL? = nil) async throws -> [CodexQuotaWindow] { try await queryWorker.perform { try $0.codexQuotaWindows(sourceRoot: sourceRoot) } }
    public nonisolated func codexQuotaHistory(sourceRoot: URL? = nil) async throws -> [CodexQuotaWindow] { try await queryWorker.perform { try $0.codexQuotaHistory(sourceRoot: sourceRoot) } }
    public func clear(source: SourceKind) throws {
        try ledger.clear(source: source)
        if source == .codex { rollouts.removeAll(); codexRoot = nil }
    }

    private static func stamp(_ file: URL, source:SourceKind) throws -> String {
        func part(_ url: URL) throws -> String {
            let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
            let date = (attrs[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
            return "\(attrs[.systemFileNumber] ?? "")/\(attrs[.size] ?? "")/\(date)"
        }
        var result = try part(file)
        let wal = URL(fileURLWithPath: file.path + "-wal")
        if FileManager.default.fileExists(atPath: wal.path) { result += try ":" + part(wal) }
        if source == .codex && SourceLocator.codexStateVersion(file) != nil {
            let config = file.deletingLastPathComponent().appending(path:"config.toml")
            result += try FileManager.default.fileExists(atPath:config.path) ? ":" + part(config) : ":no-config"
        }
        if source == .codex && SourceLocator.codexStateVersion(file) == nil { return "quota-v6:" + result }
        // A new prefix makes the next scan read the file again with the current reader.
        if source == .antigravity || source == .devinCLI || (source == .codex && SourceLocator.codexStateVersion(file) != nil) { return "sessions-v3:" + result }
        if source == .dsh { return "analytics-v2:" + result }
        if [.openCode, .zcode].contains(source) { return "analytics-v1:" + result }
        if source == .claude { return "claude-v1:" + result }
        if source == .cursor { return "v3:" + result }
        return "v2:" + result
    }
}
