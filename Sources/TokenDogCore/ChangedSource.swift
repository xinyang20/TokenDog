import Foundation

/// One layout for directory discovery, file events and reapplying known databases.
private struct SourceFileScope {
    let source: LocalSource
    let root: URL
    let trees: [URL]
    /// Additional roots outside the selected directory; each is its own discovery anchor.
    let companions: [URL]
    let isFile: Bool
    let openCodeHome: Bool
    private let selectedAnchor: URL
    private let physicalAnchor: URL

    init(_ source: LocalSource) {
        self.source = source
        let selected = source.url.standardizedFileURL
        var directory: ObjCBool = false
        let exists = FileManager.default.fileExists(atPath: selected.path, isDirectory: &directory)
        isFile = exists ? !directory.boolValue : SourceLocator.accepts(selected, kind: source.kind)
        selectedAnchor = isFile ? selected.deletingLastPathComponent() : selected
        physicalAnchor = selectedAnchor.resolvingSymlinksInPath().standardizedFileURL
        let root = isFile ? physicalAnchor.appending(path: selected.lastPathComponent) : physicalAnchor
        self.root = root
        companions = isFile || source.kind != .claude ? [] : ClaudeRoots.companions(for: root)
        if isFile {
            openCodeHome = false
            trees = []
        } else if source.kind == .antigravity {
            openCodeHome = false
            if root.lastPathComponent == "conversations" { trees = [root] }
            else if ["antigravity-cli", "antigravity"].contains(root.lastPathComponent) { trees = [root.appending(path: "conversations")] }
            else { trees = ["antigravity-cli/conversations", "antigravity/conversations"].map { root.appending(path: $0) } }
        } else if source.kind == .droid {
            openCodeHome = false
            let sessions = root.appending(path: "sessions")
            trees = root.lastPathComponent == ".factory" || FileManager.default.fileExists(atPath: sessions.path) ? [sessions] : [root]
        } else if source.kind == .claude {
            openCodeHome = false
            let projects = root.appending(path: "projects")
            let isHome = root.lastPathComponent == ".claude" || FileManager.default.fileExists(atPath: projects.path)
            trees = (isHome ? [projects, root.appending(path: "transcripts")] : [root]) + companions
        } else if source.kind == .codex {
            openCodeHome = false
            let children = ["sessions", "archived_sessions"].map { root.appending(path: $0) }
            let declaredHome =
                ProcessInfo.processInfo.environment["CODEX_HOME"].map {
                    URL(fileURLWithPath: $0).resolvingSymlinksInPath().standardizedFileURL.path == root.path
                } ?? false
            let isHome =
                selected.lastPathComponent == ".codex" || declaredHome
                || children.contains { FileManager.default.fileExists(atPath: $0.path) }
            trees = isHome ? children : [root]
        } else if source.kind == .openCode {
            let components = root.pathComponents
            let legacyDirectory =
                ["session", "message"].contains(root.lastPathComponent)
                || zip(components, components.dropFirst()).contains {
                    $0 == "storage" && ["session", "message"].contains($1)
                }
            openCodeHome = !legacyDirectory
            trees = legacyDirectory ? [root] : ["storage/message", "storage/session"].map { root.appending(path: $0) }
        } else {
            openCodeHome = false
            trees = [root]
        }
    }

    /// Preserve child symlinks for rejection. Only the user-selected anchor may
    /// resolve (/var and /private/var can both appear in macOS file callbacks).
    func anchored(_ url: URL) -> URL {
        let path = url.standardizedFileURL.path
        if path == selectedAnchor.path { return physicalAnchor }
        let prefix = selectedAnchor.path + "/"
        if path.hasPrefix(prefix) { return physicalAnchor.appending(path: String(path.dropFirst(prefix.count))) }
        return url.standardizedFileURL
    }

    func stateFile() throws -> URL? {
        guard source.kind == .codex else { return nil }
        if isFile { return SourceLocator.codexStateVersion(root) == nil ? nil : root }
        return try SourceLocator.codexStateFile(in: root)?.standardizedFileURL
    }

    var configPath: String? {
        guard source.kind == .codex else { return nil }
        if isFile && SourceLocator.codexStateVersion(root) == nil { return nil }
        return (isFile ? root.deletingLastPathComponent() : root).appending(path: "config.toml").path
    }

    var statsCache: URL? {
        guard source.kind == .claude, !isFile, trees.first?.lastPathComponent == "projects" else { return nil }
        return root.appending(path: ClaudeStatsCache.fileName)
    }

    func allowsFile(_ file: URL) throws -> Bool {
        guard SourceLocator.accepts(file, kind: source.kind) else { return false }
        if isFile { return file.path == root.path }
        if file.lastPathComponent == ClaudeStatsCache.fileName { return file.path == statsCache?.path }
        if source.kind == .codex, SourceLocator.codexStateVersion(file) != nil {
            guard file.deletingLastPathComponent().path == root.path else { return false }
            return try stateFile()?.path == file.path
        }
        if source.kind == .openCode && file.pathExtension != "json" {
            return openCodeHome && file.deletingLastPathComponent().path == root.path
                && file.lastPathComponent.hasPrefix("opencode") && file.pathExtension == "db"
        }
        if source.kind == .antigravity { return trees.contains { $0.path == file.deletingLastPathComponent().path } }
        return trees.contains { file.path.hasPrefix($0.path + "/") }
    }

    func isDiscoverable(_ url: URL) -> Bool {
        var checkedParents: [String: Bool] = [:]
        return isDiscoverable(url, checkedParents: &checkedParents)
    }

    private func isDiscoverable(_ url: URL, checkedParents: inout [String: Bool]) -> Bool {
        if url.path == root.path || companions.contains(where: { $0.path == url.path }) { return true }
        guard url.path.hasPrefix(root.path + "/") || companions.contains(where: { url.path.hasPrefix($0.path + "/") }) else { return false }
        let parent = url.deletingLastPathComponent()
        let parentAllowed: Bool
        if let known = checkedParents[parent.path] {
            parentAllowed = known
        } else {
            parentAllowed = isDiscoverable(parent, checkedParents: &checkedParents)
            checkedParents[parent.path] = parentAllowed
        }
        guard parentAllowed, !url.lastPathComponent.hasPrefix("."),
            let info = try? url.resourceValues(forKeys: [.isSymbolicLinkKey, .isPackageKey, .isHiddenKey])
        else { return false }
        return info.isSymbolicLink != true && info.isPackage != true && info.isHidden != true
    }

    func isRelevantDirectory(_ file: URL) -> Bool {
        guard !isFile else { return false }
        return file.path == root.path
            || trees.contains {
                file.path == $0.path || file.path.hasPrefix($0.path + "/") || $0.path.hasPrefix(file.path + "/")
            }
    }

    func candidateFiles() throws -> [URL] {
        let fm = FileManager.default
        let info = try root.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey])
        if isFile {
            guard info.isRegularFile == true, info.isSymbolicLink != true, try allowsFile(root) else {
                throw ImportError.incompatibleFormat
            }
            return [root]
        }
        guard info.isDirectory == true else { throw ImportError.noSource }
        var candidates = Set<URL>()
        if let state = try stateFile(), isDiscoverable(state) { candidates.insert(state) }
        if let stats = statsCache, isDiscoverable(stats),
            (try? stats.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])).map({ $0.isRegularFile == true && $0.isSymbolicLink != true }) == true {
            candidates.insert(stats)
        }
        if openCodeHome {
            for entry in try fm.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isRegularFileKey]) {
                let file = entry.standardizedFileURL
                guard file.pathExtension == "db", try allowsFile(file), isDiscoverable(file),
                    try entry.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true
                else { continue }
                candidates.insert(file)
            }
        }
        var checkedParents: [String: Bool] = [:]
        for directory in trees where fm.fileExists(atPath: directory.path) && isDiscoverable(directory) {
            var traversalError: Error?
            guard
                let enumerator = fm.enumerator(
                    at: directory, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey],
                    options: source.kind == .antigravity ? [.skipsHiddenFiles, .skipsSubdirectoryDescendants] : [.skipsHiddenFiles, .skipsPackageDescendants],
                    errorHandler: { _, error in
                        traversalError = error
                        return true
                    })
            else { throw ImportError.unreadable }
            for case let file as URL in enumerator {
                try Task.checkCancellation()
                guard SourceLocator.accepts(file, kind: source.kind),
                    try file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true
                else { continue }
                let candidate = file.standardizedFileURL
                if try allowsFile(candidate), isDiscoverable(candidate, checkedParents: &checkedParents) {
                    candidates.insert(candidate)
                }
            }
            if let traversalError { throw traversalError }
        }
        if source.kind == .droid {
            return candidates.sorted { lhs, rhs in
                let a = DroidFiles.id(lhs), b = DroidFiles.id(rhs)
                if a != b { return a < b }
                let earlier = try? lhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
                let later = try? rhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
                if let earlier, let later, earlier != later { return earlier < later }
                return lhs.path < rhs.path
            }
        }
        return candidates.sorted {
            // The aggregate is checked against transcripts already in the ledger.
            if source.kind == .claude, ($0.lastPathComponent == ClaudeStatsCache.fileName) != ($1.lastPathComponent == ClaudeStatsCache.fileName) {
                return $1.lastPathComponent == ClaudeStatsCache.fileName
            }
            let left = SourceLocator.codexStateVersion($0) != nil
            let right = SourceLocator.codexStateVersion($1) != nil
            if source.kind == .codex && left != right { return left }
            if ($0.pathExtension == "json") != ($1.pathExtension == "json") { return $0.pathExtension == "json" }
            return $0.path < $1.path
        }
    }
}

extension SourceLocator {
    /// Directories to watch for a source, including roots outside the selected directory.
    public static func watchRoots(for source: LocalSource) -> [URL] {
        let scope = SourceFileScope(source)
        if source.kind == .antigravity && !scope.isFile { return scope.trees }
        return [source.url] + scope.companions
    }

    static func files(for source: LocalSource) throws -> [URL] {
        let files = try SourceFileScope(source).candidateFiles()
        guard !files.isEmpty else { throw ImportError.noSource }
        return files
    }

    private static func baseFile(_ url: URL) -> URL {
        let path = url.standardizedFileURL.path
        guard let suffix = ["-wal", "-shm", "-journal"].first(where: { path.hasSuffix($0) }) else {
            return url.standardizedFileURL
        }
        let database = URL(fileURLWithPath: String(path.dropLast(suffix.count)))
        return ["db", "sqlite", "sqlite3"].contains(database.pathExtension) ? database : url.standardizedFileURL
    }

    public static func shouldObserve(_ url: URL, for source: LocalSource) -> Bool {
        let scope = SourceFileScope(source)
        let file = scope.anchored(baseFile(url))
        if source.kind == .droid && DroidFiles.indexURLs(for: source).contains(where: { $0.path == file.path }) { return true }
        if file.path == scope.configPath || file.path == scope.root.path { return true }
        guard scope.isDiscoverable(file) else { return false }
        if (try? file.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
            return scope.isRelevantDirectory(file)
        }
        if source.kind == .droid, let settings = DroidFiles.settings(forTranscript: file) {
            return (try? scope.allowsFile(settings)) == true
        }
        return (try? scope.allowsFile(file)) == true
    }

    /// nil requests a full pass only when an authorized directory has changed.
    static func changedFiles(_ changed: Set<URL>, for source: LocalSource) throws -> [URL]? {
        let scope = SourceFileScope(source)
        var result: Set<URL> = []
        for change in changed {
            var file = scope.anchored(baseFile(change))
            if source.kind == .droid {
                if DroidFiles.indexURLs(for: source).contains(where: { $0.path == file.path }) { return nil }
                if let settings = DroidFiles.settings(forTranscript: file) { file = settings }
            }
            if file.path == scope.configPath {
                guard let state = try scope.stateFile() else { continue }
                file = state
            }
            guard scope.isDiscoverable(file) else { continue }
            var directory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: file.path, isDirectory: &directory) else { continue }
            if directory.boolValue {
                if scope.isRelevantDirectory(file) { return nil }
                continue
            }
            guard try scope.allowsFile(file) else { continue }
            let info = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            if info.isRegularFile == true, info.isSymbolicLink != true { result.insert(file) }
        }
        return result.sorted { $0.path < $1.path }
    }
}
