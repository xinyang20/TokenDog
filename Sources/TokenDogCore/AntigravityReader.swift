import Foundation

/// Only generation counters and session metadata are projected. Unknown wire fields are skipped.
enum AntigravityReader {
    private struct Fields {
        var numbers = [Int: UInt64]()
        var payloads = [Int: Data]()
        var nonIntegerFields = Set<Int>()

        var repeated: [Data] = []

        init(_ data: Data, collect fieldToCollect: Int? = nil) throws {
            // Data slices share their backing storage, including large unselected fields.
            var index = data.startIndex
            func varint() throws -> UInt64 {
                var value: UInt64 = 0
                for shift in stride(from: 0, through: 63, by: 7) {
                    guard index < data.endIndex else { throw ImportError.incompatibleFormat }
                    let b = data[index]
                    index += 1
                    guard shift != 63 || b <= 1 else { throw ImportError.incompatibleFormat }
                    value |= UInt64(b & 127) << shift
                    if b < 128 { return value }
                }
                throw ImportError.incompatibleFormat
            }
            while index < data.endIndex {
                let tag = try varint()
                let field = Int(tag >> 3)
                guard field > 0 else { throw ImportError.incompatibleFormat }
                let length: Int
                switch tag & 7 {
                case 0: numbers[field] = try varint(); continue
                case 1: length = 8
                case 5: length = 4
                case 2:
                    guard let n = Int(exactly: try varint()) else { throw ImportError.incompatibleFormat }
                    length = n
                default: throw ImportError.incompatibleFormat
                }
                nonIntegerFields.insert(field)
                guard length <= data.endIndex - index else { throw ImportError.incompatibleFormat }
                if tag & 7 == 2 {
                    let payload = data[index..<(index + length)]
                    payloads[field] = payload
                    if field == fieldToCollect { repeated.append(payload) }
                }
                index += length
            }
        }
        func nested(_ key: Int) throws -> Fields? { try payloads[key].map { try Fields($0) } }
        func text(_ key: Int) -> String? {
            guard let data = payloads[key], !data.isEmpty, data.count <= 4096 else { return nil }
            return String(data: data, encoding: .utf8)
        }
        func count(_ key: Int) throws -> Int? {
            guard !nonIntegerFields.contains(key) else { throw ImportError.incompatibleFormat }
            guard let raw = numbers[key] else { return nil }
            guard let n = Int(exactly: raw) else { throw ImportError.incompatibleFormat }
            return n
        }
        var milliseconds: Double? {
            let seconds = numbers[1] ?? 0, nanos = numbers[2] ?? 0
            guard seconds <= 315_576_000_000, nanos < 1_000_000_000 else { return nil }
            return Double(seconds) * 1000 + Double(nanos) / 1e6
        }
        func body(_ key: Int) -> String? {
            guard let data = payloads[key], !data.isEmpty else { return nil }
            return String(data: data, encoding: .utf8)
        }
        var timestamp: Date? {
            guard let seconds = numbers[1], (946684800...4102444800).contains(seconds),
                  (numbers[2] ?? 0) < 1_000_000_000 else { return nil }
            return Date(timeIntervalSince1970: Double(seconds) + Double(numbers[2] ?? 0) / 1e9)
        }
    }

    static func read(_ file: URL) throws -> [UsageEvent] {
        try observation(file).events
    }

    static func messages(_ file: URL, append: (String, String?) throws -> Void) throws {
        try SQLiteSourceSnapshot.read(file) { db in
            guard try db.columns(in: "steps").isSuperset(of: ["idx", "step_type", "step_payload"]) else { return }
            let query = try db.prepare("SELECT step_type, step_payload FROM steps WHERE step_type IN (14,15) AND length(step_payload)<=16777216 ORDER BY idx")
            while try query.next() {
                try Task.checkCancellation()
                guard let data = query.blob(1) else { continue }
                let step = try Fields(data)
                if query.integer(0) == 14, let payload = step.payloads[19] {
                    let user = try Fields(payload, collect: 3)
                    let fragments = try user.repeated.compactMap { try Fields($0).body(1) }
                    try append("user", fragments.isEmpty ? user.body(2) ?? user.body(1) : fragments.joined(separator: ""))
                } else if query.integer(0) == 15, let reply = try step.nested(20) {
                    try append("assistant", reply.body(8) ?? reply.body(1))
                }
            }
        }
    }

    static func observation(_ file: URL) throws -> (events: [UsageEvent], sessions: [SessionMetadata]) {
        let session = file.deletingPathExtension().lastPathComponent.lowercased()
        return try SQLiteSourceSnapshot.read(file) { db in
            let query = try db.prepare("SELECT name FROM pragma_table_list WHERE schema='main' AND type='table' AND name IN ('gen_metadata','steps','trajectory_metadata_blob')")
            var tables = Set<String>()
            while try query.next() { if let name = query.text(0) { tables.insert(name) } }
            guard tables.contains("gen_metadata"), try db.columns(in: "gen_metadata").isSuperset(of: ["idx", "data"]) else { throw ImportError.incompatibleFormat }
            var project: String?, created: Date?
            var parents = Set<String>(), subagent = false
            func noteParent(_ value: String?) {
                if let value, let uuid = UUID(uuidString: value), uuid.uuidString.lowercased() != session {
                    parents.insert(uuid.uuidString.lowercased())
                }
            }
            if tables.contains("trajectory_metadata_blob"), try db.columns(in: "trajectory_metadata_blob").contains("data") {
                let query = try db.prepare("SELECT CASE WHEN length(data) <= 4194304 THEN data END FROM trajectory_metadata_blob LIMIT 1")
                if try query.next(), let blob = query.blob(0) {
                    let meta = try Fields(blob)
                    noteParent(meta.text(5))
                    subagent = meta.payloads[8] != nil
                    created = try meta.nested(2)?.timestamp
                    let uri = try meta.nested(1)?.text(1) ?? meta.text(7)
                    if let uri, let url = URL(string: uri), url.isFileURL { project = url.path }
                }
            }
            var stepDates = [String: Date](), ambiguous = Set<String>()
            if tables.contains("steps"), try db.columns(in: "steps").isSuperset(of: ["step_type", "metadata"]) {
                let steps = try db.prepare("SELECT CASE WHEN length(metadata) <= 4194304 THEN metadata END FROM steps WHERE step_type=15")
                while try steps.next() {
                    try Task.checkCancellation()
                    guard let blob = steps.blob(0) else { continue }
                    let step = try Fields(blob)
                    guard let date = try step.nested(1)?.timestamp else { continue }
                    let response = try step.nested(9)?.text(11).map { "response/" + $0 }
                    let index = try step.nested(20)?.count(3).map { "index/" + String($0) }
                    for id in [response, index].compactMap({ $0 }) {
                        if let prior = stepDates.updateValue(date, forKey: id), prior != date { ambiguous.insert(id) }
                    }
                }
            }
            let rows = try db.prepare("SELECT idx, CASE WHEN length(data) <= 67108864 THEN data END FROM gen_metadata ORDER BY idx")
            var records = [String: UsageEvent]()
            while try rows.next() {
                try Task.checkCancellation()
                guard let idx = rows.integer(0), let blob = rows.blob(1) else { throw ImportError.incompatibleFormat }
                guard let modelData = try Fields(blob).payloads[1] else { continue }
                let model = try Fields(modelData, collect: 20)
                for entry in model.repeated {
                    let pair = try Fields(entry)
                    if pair.text(1) == "parent_cascade_id" { noteParent(pair.text(2)) }
                    if pair.text(1) == "subagent_type", pair.text(2) != nil { subagent = true }
                }
                guard let usage = try model.nested(4) else { continue }
                let response = usage.text(11)
                let identity = response.map { "response/" + $0 } ?? "index/" + String(idx)
                let stamp = try model.nested(9)?.nested(4)?.timestamp ?? (ambiguous.contains(identity) ? nil : stepDates[identity])
                let input = try usage.count(2), cache = try usage.count(5)
                // Field 3 includes thinking. Fields 9/10 have conflicting interpretations across clients.
                // Either way their sum is the aggregate output, never an extra charge on top of field 3.
                let split = try [usage.count(9), usage.count(10)]
                let aggregate = try usage.count(3)
                let output: Int?
                if split.contains(where: { $0 != nil }) {
                    let sum = (split[0] ?? 0).addingReportingOverflow(split[1] ?? 0)
                    guard !sum.overflow, aggregate == nil || aggregate == sum.partialValue else { throw ImportError.incompatibleFormat }
                    output = aggregate ?? sum.partialValue
                } else { output = aggregate }
                guard input != nil || output != nil || cache != nil else { continue }
                // In a metered generation the scalar cache counter is omitted on a miss.
                let wait = try model.nested(11)?.milliseconds
                let stream = try model.nested(12)?.milliseconds
                let totalMS = wait.flatMap { w in stream.map { w + $0 } }
                let context = try model.nested(9)?.nested(10)
                let prompt = (input ?? 0).addingReportingOverflow(cache ?? 0)
                guard !prompt.overflow else { throw ImportError.incompatibleFormat }
                let event = UsageEvent(id: "antigravity/" + session + "/" + identity, source: .antigravity,
                    sessionID: session, project: project, model: model.text(19) ?? model.text(21),
                    timestamp: stamp, input: input ?? 0, output: output, cacheRead: cache ?? 0,
                    durationMS: totalMS, firstTokenMS: wait,
                    contextTokens: prompt.partialValue, contextWindow: try context?.count(4))
                if let old = records[event.id], old != event { throw ImportError.incompatibleFormat }
                records[event.id] = event
            }
            var resolver = ProjectResolver()
            let location = resolver.resolve(directory: project)
            let parent = parents.count == 1 ? parents.first : nil
            let metadata = SessionMetadata(source: .antigravity, id: session, project: location.key,
                projectName: location.name, directory: project, startedAt: created, parentID: parent,
                role: subagent || !parents.isEmpty ? "subagent" : nil, gitOrigin: location.origin)
            return (Array(records.values), [metadata])
        }
    }
}
