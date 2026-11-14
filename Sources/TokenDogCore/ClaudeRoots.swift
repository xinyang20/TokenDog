import Foundation

/// Claude Code transcript roots beside the selected `~/.claude`, as read by ccusage, tokscale and CodexBar:
/// the XDG location and Claude Desktop's retained Code/Cowork sessions (`.claude/projects|transcripts`).
/// `audit.jsonl` is another copy of the same API traffic and is not a root.
enum ClaudeRoots {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var cache: [String: (at: Date, roots: [URL])] = [:]
    private static let skipped: Set<String> = [".build", ".git", "build", "DerivedData", "node_modules", "outputs", "target", "uploads"]

    static func companions(for root: URL, home: URL = FileManager.default.homeDirectoryForCurrentUser,
                           environment: [String: String] = ProcessInfo.processInfo.environment) -> [URL] {
        // An explicit CLAUDE_CONFIG_DIR replaces the default lookup.
        guard (environment["CLAUDE_CONFIG_DIR"] ?? "").trimmingCharacters(in: .whitespaces).isEmpty,
              root.standardizedFileURL.path == home.appending(path: ".claude").resolvingSymlinksInPath().standardizedFileURL.path
        else { return [] }
        let key = home.path
        if let hit = lock.withLock({ cache[key] }), Date().timeIntervalSince(hit.at) < 60 { return hit.roots }
        var roots = ["projects", "transcripts"].map { home.appending(path: ".config/claude/" + $0) }
        for app in ["Claude", "Claude-3p"] {
            for name in ["local-agent-mode-sessions", "claude-code-sessions"] {
                roots += desktop(home.appending(path: "Library/Application Support/\(app)/\(name)"))
            }
        }
        let found = roots.filter(isDirectory).map { $0.standardizedFileURL }
        lock.withLock { cache[key] = (Date(), found) }
        return found
    }

    private static func isDirectory(_ url: URL) -> Bool {
        guard let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]) else { return false }
        return values.isDirectory == true && values.isSymbolicLink != true
    }

    private static func desktop(_ base: URL) -> [URL] {
        var result: [URL] = []
        var queue = [(base, 0)]
        while !queue.isEmpty {
            let (folder, depth) = queue.removeFirst()
            guard let children = try? FileManager.default.contentsOfDirectory(
                at: folder, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey]) else { continue }
            for child in children.sorted(by: { $0.path < $1.path }) where isDirectory(child) {
                let name = child.lastPathComponent
                if name == ".claude" {
                    result += ["projects", "transcripts"].map { child.appending(path: $0) }
                } else if depth < 6, !skipped.contains(name), !name.hasPrefix(".") {
                    queue.append((child, depth + 1))
                }
            }
        }
        return result
    }
}
