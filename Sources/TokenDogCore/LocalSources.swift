import Foundation

public enum SourceLocator {
    public static func defaults(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> [LocalSource] {
        let environment = ProcessInfo.processInfo.environment
        let data = environment["XDG_DATA_HOME"].map { URL(fileURLWithPath: $0) } ?? home.appending(path: ".local/share")
        let locations: [SourceKind: URL] = [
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

    static func files(for source: LocalSource) throws -> [URL] {
        let fm = FileManager.default
        let root = source.url.standardizedFileURL
        let state = try root.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey])
        if state.isRegularFile == true {
            guard accepts(root, kind: source.kind) else { throw ImportError.incompatibleFormat }
            return [root]
        }
        guard state.isDirectory == true else { throw ImportError.noSource }
        var roots = [root]
        if source.kind == .codex {
            let children = ["sessions", "archived_sessions"].map { root.appending(path: $0) }
            let available = children.filter { fm.fileExists(atPath: $0.path) }
            if !available.isEmpty { roots = available }
            else if root.lastPathComponent == ".codex" { throw ImportError.noSource }
        }
        var files: [URL] = []
        if source.kind == .openCode {
            if root.lastPathComponent != "message" {
                files = try fm.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                    .filter { $0.lastPathComponent.hasPrefix("opencode") && $0.pathExtension == "db" && (try? $0.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) != true }
                roots = [root.appending(path: "storage/message")].filter { fm.fileExists(atPath: $0.path) }
            }
        }
        for directory in roots {
            var traversalError: Error?
            guard let enumerator = fm.enumerator(at: directory, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey],
                options: [.skipsHiddenFiles, .skipsPackageDescendants], errorHandler: { _, error in
                    traversalError = error
                    return true
                }) else { throw ImportError.unreadable }
            for case let url as URL in enumerator {
                try Task.checkCancellation()
                guard accepts(url, kind: source.kind) else { continue }
                let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                if values.isRegularFile == true, values.isSymbolicLink != true { files.append(url) }
            }
            if let traversalError { throw traversalError }
        }
        guard !files.isEmpty else { throw ImportError.noSource }
        return files.sorted {
            // Prefer current database records to legacy JSON when both have the same message id.
            if ($0.pathExtension == "json") != ($1.pathExtension == "json") { return $0.pathExtension == "json" }
            return $0.path < $1.path
        }
    }

    private static func accepts(_ file: URL, kind: SourceKind) -> Bool {
        let name = file.lastPathComponent
        switch kind {
        case .codex:
            return name.hasPrefix("rollout-") && [".jsonl", ".jsonl.zst", ".jsonl.zstd"].contains(where: name.hasSuffix)
        case .dsh:
            return ["session", "session.v3", "session.v4"].contains { stem in
                [".jsonl", ".jsonl.zst", ".jsonl.zstd"].contains { name == stem + $0 }
            }
        case .devinDesktop: return name.hasSuffix(".ndjson")
        case .cursor: return (name.hasPrefix("usage") && name.hasSuffix(".json")) || name.hasSuffix(".csv")
        case .devinCLI: return name == "sessions.db"
        case .openCode: return ["sqlite", "db", "sqlite3"].contains(file.pathExtension) ||
                (name.hasPrefix("msg_") && file.pathExtension == "json")
        case .zcode: return ["sqlite", "db", "sqlite3"].contains(file.pathExtension)
        }
    }
}

public actor TokenDogService {
    private let ledger: UsageLedger
    private var pendingCursorRows: [UsageEvent] = []

    public init(databaseURL: URL) throws {
        self.ledger = try UsageLedger(url: databaseURL)
    }

    public func refresh(_ source: LocalSource) throws -> ScanReport {
        var report = ScanReport()
        let previous = try ledger.knownFileKeys(for: source.kind)
        let files: [URL]
        do { files = try SourceLocator.files(for: source) }
        catch {
            if !previous.isEmpty, error as? ImportError == .noSource || (error as NSError).code == NSFileNoSuchFileError || (error as NSError).code == NSFileReadNoSuchFileError {
                report.missingPreviouslySeen = previous.count
                return report
            }
            throw error
        }
        let current = Set(files.map { source.kind.rawValue + ":" + $0.path })
        report.missingPreviouslySeen = previous.filter { !current.contains($0) }.count
        var legacyOpenCodeChanged = false
        for file in files {
            try Task.checkCancellation()
            do {
                let key = source.kind.rawValue + ":" + file.path
                let before = try Self.stamp(file)
                let reapplyDatabase = source.kind == .openCode && file.pathExtension == "db" && legacyOpenCodeChanged
                if !reapplyDatabase, try ledger.stamp(for: key) == before { report.filesSkipped += 1; continue }
                let events: [UsageEvent]
                var windows: [CodexQuotaWindow] = []
                switch source.kind {
                case .codex:
                    (events, windows) = try LogReaders.readWithQuota(file, source: .codex)
                case .dsh: events = try LogReaders.read(file, source: .dsh)
                case .openCode where file.pathExtension == "json": events = try LegacyOpenCodeReader.read(file)
                case .devinCLI, .openCode, .zcode: events = try DatabaseReaders.read(file, source: source.kind)
                case .cursor: events = try CursorReader.read(file)
                case .devinDesktop: events = try DesktopUsageReader.read(file)
                }
                try Task.checkCancellation()
                guard try Self.stamp(file) == before else { throw ImportError.sourceChanged }
                try ledger.upsert(events, fileKey: key, stamp: before, quotas: windows)
                if source.kind == .openCode && file.pathExtension == "json" { legacyOpenCodeChanged = true }
                report.filesRead += 1
                report.imported += events.count
            } catch is CancellationError { throw CancellationError() }
            catch {
                report.filesFailed += 1
                if report.firstFailure == nil { report.firstFailure = error.localizedDescription }
            }
        }
        return report
    }

    public func events(cursorUserDirectory: URL? = nil, preferredCursorCSV: URL? = nil, cursorCoverage: DateInterval? = nil) throws -> [UsageEvent] {
        let all = try ledger.events()
        let projects = try cursorUserDirectory.map { try CursorWorkspaceIndex.load(userDirectory: $0) } ?? [:]
        let reconciled = CursorReader.reconcile(all, projects: projects, preferredCSV: preferredCursorCSV, coverage: cursorCoverage)
        pendingCursorRows = reconciled.pending
        let cliSessions = Set(all.lazy.filter { $0.source == .devinCLI }.map(\.sessionID))
        let measuredCLI = Set(all.lazy.filter { $0.source == .devinCLI && ($0.total ?? 0) > 0 }.map(\.sessionID))
        // A placeholder CLI row is not evidence against measured ACP usage for the same session.
        let preferDesktop = Set(all.lazy.filter { $0.source == .devinDesktop && ($0.total ?? 0) > 0 }.map(\.sessionID))
            .subtracting(measuredCLI)
        return reconciled.events.filter { row in
            switch row.source {
            case .devinCLI: !preferDesktop.contains(row.sessionID)
            case .devinDesktop: preferDesktop.contains(row.sessionID) || !cliSessions.contains(row.sessionID)
            default: true
            }
        }
    }

    public func cursorReviewCount() throws -> Int { pendingCursorRows.count }
    public func cursorPending() -> [UsageEvent] { pendingCursorRows }
    public func codexQuotaWindows() throws -> [CodexQuotaWindow] { try ledger.codexQuotaWindows() }
    public func clear(source: SourceKind) throws { try ledger.clear(source: source) }

    private static func stamp(_ file: URL) throws -> String {
        func part(_ url: URL) throws -> String {
            let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
            let date = (attrs[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
            return "\(attrs[.systemFileNumber] ?? "")/\(attrs[.size] ?? "")/\(date)"
        }
        var result = try part(file)
        let wal = URL(fileURLWithPath: file.path + "-wal")
        if FileManager.default.fileExists(atPath: wal.path) { result += try ":" + part(wal) }
        return "v2:" + result
    }
}
