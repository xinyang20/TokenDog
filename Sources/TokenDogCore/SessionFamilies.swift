import Foundation

public struct SessionFamily: Sendable {
    public let main: LedgerSession
    public var children: [LedgerSession]
}

public struct SessionFamilyPage: Sendable {
    public let families: [SessionFamily]
    public let total: Int
}

extension SessionFamily {
    private struct Key: Hashable {
        let source: SourceKind
        let id: String
        init(_ session: LedgerSession) {
            source = session.metadata.source
            id = session.metadata.id
        }
        init(_ source: SourceKind, _ id: String) { self.source = source; self.id = id }
    }

    /// Paginate only after folding the whole filtered scope. Orphans remain visible.
    /// Multiple generations share a single disclosure level under the visible root.
    static func page(_ sorted: [LedgerSession], search: String, limit: Int, offset: Int) throws -> SessionFamilyPage {
        let byID = Dictionary(uniqueKeysWithValues: sorted.map { (Key($0), $0) })
        var roots = [Key: Key]()
        func root(for key: Key) -> Key {
            if let saved = roots[key] { return saved }
            var path = [Key](), seen = Set<Key>(), current = key
            while let row = byID[current], roots[current] == nil {
                guard seen.insert(current).inserted else {
                    for id in path { roots[id] = id }
                    return key
                }
                path.append(current)
                guard let parent = row.metadata.parentID, row.metadata.isSubagent else { break }
                let next = Key(current.source, parent)
                guard byID[next] != nil else { break }
                current = next
            }
            let result = roots[current] ?? current
            for id in path { roots[id] = result }
            return result
        }
        var members = [Key: [LedgerSession]]()
        for row in sorted {
            try Task.checkCancellation()
            let key = Key(row), main = root(for: key)
            if key != main { members[main, default: []].append(row) }
        }
        func matches(_ row: LedgerSession) -> Bool {
            [row.metadata.title, row.metadata.projectName, row.metadata.directory].contains { $0?.localizedCaseInsensitiveContains(search) == true }
        }
        var result = [SessionFamily](), total = 0
        for row in sorted {
            let id = Key(row)
            guard roots[id] == id else { continue }
            var children = members[id] ?? []
            if !search.isEmpty && !matches(row) {
                children = children.filter(matches)
                if children.isEmpty { continue }
            }
            defer { total += 1 }
            if total >= offset && result.count < limit { result.append(SessionFamily(main: row, children: children)) }
        }
        return SessionFamilyPage(families: result, total: total)
    }
}
