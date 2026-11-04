import Foundation

/// Reads only an explicitly selected Cursor User directory. Conversation and
/// workspace ids must match; paths, model names and titles cannot prove a join.
public enum CursorWorkspaceIndex {
    public static func load(userDirectory: URL) throws -> [String: String] {
        let user = userDirectory.resolvingSymlinksInPath().standardizedFileURL
        let file = user.appendingPathComponent("globalStorage/state.vscdb")
        guard contained(file, in: user) else { throw ImportError.unreadable }
        let workspaces: [String: Set<String>] = try SQLiteSourceSnapshot.read(file) { db in
            let columns = try db.columns(in: "composerHeaders")
            let query: SQLiteStatement
            if columns.contains("composerId"), columns.contains("workspaceId") {
                query = try db.prepare("SELECT composerId,workspaceId FROM composerHeaders WHERE workspaceId IS NOT NULL")
            } else if columns.isSuperset(of: ["composerId","value"]) {
                query = try db.prepare("""
                    SELECT composerId,json_extract(value,'$.workspaceId') FROM composerHeaders
                    WHERE json_valid(value) AND json_type(value,'$.workspaceId')='text'
                    """)
            } else {
                guard try db.columns(in: "ItemTable").isSuperset(of: ["key","value"]) else {
                    throw DatabaseError.incompatibleSource
                }
                query = try db.prepare("""
                    SELECT json_extract(h.value,'$.composerId'),json_extract(h.value,'$.workspaceId')
                    FROM ItemTable i JOIN json_each(i.value,'$.allComposers') h
                    WHERE i.key='composer.composerHeaders' AND json_valid(i.value) AND h.type='object'
                    """)
            }
            var result: [String: Set<String>] = [:]
            while try query.next() {
                try Task.checkCancellation()
                guard let id = query.text(0), !id.isEmpty, let workspace = query.text(1), validComponent(workspace) else { continue }
                result[id, default: []].insert(workspace)
            }
            return result
        }
        var paths: [String: String] = [:]
        for workspace in Set(workspaces.values.flatMap { $0 }) {
            try Task.checkCancellation()
            let index = user.appendingPathComponent("workspaceStorage").appendingPathComponent(workspace).appendingPathComponent("workspace.json")
            guard contained(index, in: user), FileManager.default.fileExists(atPath: index.path) else { continue }
            let data = try Data(contentsOf: index)
            guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let raw = object["folder"] as? String, let url = URL(string: raw), url.isFileURL,
                  url.host == nil || url.host == "" || url.host == "localhost", url.path.hasPrefix("/") else { continue }
            paths[workspace] = url.standardizedFileURL.path
        }
        return workspaces.compactMapValues { keys in
            guard keys.count == 1, let key = keys.first else { return nil }
            return paths[key]
        }
    }

    private static func validComponent(_ id: String) -> Bool {
        !id.isEmpty && id.utf8.count <= 128 && id.utf8.allSatisfy {
            (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || $0 == 45 || $0 == 95
        }
    }

    private static func contained(_ child: URL, in root: URL) -> Bool {
        child.resolvingSymlinksInPath().standardizedFileURL.path.hasPrefix(root.path + "/")
    }
}
