import Foundation

public enum ProjectGrouping {
    /// Full paths distinguish equally named repos. A linked worktree's .git file is a boundary too.
    public static func displayNames(for paths: Set<String>, aliases: [String: String]) -> [String: String] {
        var result: [String: String] = [:]
        for path in paths {
            if let alias = aliases[path] { result[path] = alias; continue }
            guard path.hasPrefix("/") else { result[path] = path; continue }
            var cursor = URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL
            result[path] = cursor.path
            while cursor.path != "/" {
                if FileManager.default.fileExists(atPath: cursor.appending(path: ".git").path) {
                    result[path] = aliases[cursor.path] ?? cursor.path
                    break
                }
                cursor.deleteLastPathComponent()
            }
        }
        return result
    }
}
