import Foundation

/// A Devin agent is a branch in the owner's message forest. The main and agent
/// heads can share history. Only nodes exclusive to one agent move to its session.
enum DevinBranches {
    static func supported(_ db: SQLiteConnection) throws -> Bool {
        try db.columns(in: "subagent_heads").isSuperset(of: ["session_id","agent_id","chain_node_id"])
            && db.columns(in: "sessions").isSuperset(of: ["id","main_chain_id"])
            && db.columns(in: "message_nodes").isSuperset(of: ["session_id","node_id","parent_node_id"])
    }

    static let prefix = "devin-branch:"
    static let ownership = """
        WITH RECURSIVE heads(owner,agent,node) AS (
          SELECT h.session_id,h.agent_id,h.chain_node_id FROM subagent_heads h JOIN sessions s
            ON s.id=h.session_id WHERE s.main_chain_id IS NOT NULL AND h.agent_id<>''
          UNION SELECT s.id,'',s.main_chain_id FROM sessions s JOIN subagent_heads h ON h.session_id=s.id
        ), ancestors(owner,agent,node) AS (
          SELECT * FROM heads UNION SELECT a.owner,a.agent,m.parent_node_id FROM ancestors a JOIN message_nodes m
            ON m.session_id=a.owner AND m.node_id=a.node WHERE m.parent_node_id IS NOT NULL
        ), owned AS (
          SELECT owner,node,'devin-branch:'||length(cast(owner AS BLOB))||':'||owner||':'||min(agent) AS branch
          FROM ancestors GROUP BY owner,node HAVING count(*)=1 AND min(agent)<>''
        )
        """
    static let join = "LEFT JOIN owned ON owned.owner=m.session_id AND owned.node=m.node_id"
    static func metadata(_ db: SQLiteConnection, parents: [SessionMetadata]) throws -> [SessionMetadata] {
        guard try supported(db) else { return [] }
        let indexed = Dictionary(uniqueKeysWithValues: parents.map { ($0.id, $0) })
        let q = try db.prepare("SELECT session_id,agent_id FROM subagent_heads WHERE agent_id<>''")
        var rows: [SessionMetadata] = []
        while try q.next() {
            guard let id = q.text(0), let agent = q.text(1), let parent = indexed[id] else { continue }
            let child = prefix + String(id.utf8.count) + ":" + id + ":" + agent
            rows.append(SessionMetadata(source: .devinCLI, id: child, title: agent, project: parent.project,
                projectName: parent.projectName, directory: parent.directory, parentID: id, role: "subagent", gitOrigin: parent.gitOrigin))
        }
        return rows
    }
}
