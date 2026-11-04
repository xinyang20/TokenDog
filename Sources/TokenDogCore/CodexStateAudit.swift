import Foundation

public struct CodexThreadAudit: Identifiable, Sendable {
    public enum Status: String, CaseIterable, Sendable {
        case matched = "一致"
        case different = "差异"
        case noDetails = "账本无明细"
        case incompleteDetails = "明细计量不完整"
        case noStateRow = "状态库无此线程"
        case noStateCount = "状态库无计数"
        case neitherCountNorDetails = "状态计数与明细均缺失"
    }

    public let id: String
    public let directory: String?
    public let stateTokens: Int?
    public let detailEvents: Int
    public let unknownEvents: Int
    public let detailTokens: Decimal?
    public let stateRowPresent: Bool

    public var status: Status {
        guard stateRowPresent else { return .noStateRow }
        if detailEvents == 0 && stateTokens == nil { return .neitherCountNorDetails }
        guard detailEvents > 0 else { return .noDetails }
        guard let stateTokens else { return .noStateCount }
        guard unknownEvents == 0, let detailTokens else { return .incompleteDetails }
        return detailTokens == Decimal(stateTokens) ? .matched : .different
    }

    /// Positive means more tokens in the ledger than in the state database.
    public var difference: Decimal? {
        guard stateRowPresent, let stateTokens, detailEvents > 0, unknownEvents == 0, let detailTokens else { return nil }
        return detailTokens - Decimal(stateTokens)
    }
}

public enum CodexStateAudit {
    private struct ThreadState {
        let tokens: Int?
        let directory: String?
    }

    struct Details: Sendable {
        var count = 0
        var unknown = 0
        var tokens: Decimal = 0
    }

    /// Compare an explicitly chosen index with already-imported, all-time Codex
    /// events. Nothing from the index is imported into the usage ledger.
    public static func compare(stateDatabase url: URL, events: [UsageEvent]) throws -> [CodexThreadAudit] {
        var totals: [String: Details] = [:]
        for event in events where event.source == .codex {
            try Task.checkCancellation()
            totals[event.sessionID, default: Details()].count += 1
            if let total = event.total {
                totals[event.sessionID, default: Details()].tokens += Decimal(total)
            } else {
                totals[event.sessionID, default: Details()].unknown += 1
            }
        }
        return try compare(stateDatabase: url, totals: totals)
    }

    static func compare(stateDatabase url: URL, totals: [String: Details]) throws -> [CodexThreadAudit] {
        guard url.pathExtension.lowercased() == "sqlite", url.deletingPathExtension().lastPathComponent.hasPrefix("state_") else {
            throw ImportError.incompatibleFormat
        }
        let states = try SQLiteSourceSnapshot.read(url) { db -> [String: ThreadState] in
            let fields = try db.columns(in: "threads")
            guard fields.contains("id") else { throw ImportError.incompatibleFormat }
            let tokens = fields.contains("tokens_used") ? "tokens_used" : "NULL"
            let cwd = fields.contains("cwd") ? "cwd" : "NULL"
            let query = try db.prepare("SELECT id,\(tokens),\(cwd) FROM threads")
            var result: [String: ThreadState] = [:]
            while try query.next() {
                try Task.checkCancellation()
                guard let id = query.text(0), !id.isEmpty, result[id] == nil else { throw ImportError.incompatibleFormat }
                result[id] = ThreadState(tokens: query.integer(1).flatMap { $0 >= 0 ? $0 : nil }, directory: query.text(2))
            }
            return result
        }
        return Set(states.keys).union(totals.keys).sorted().map { id in
            let state = states[id]
            let detail = totals[id] ?? Details()
            return CodexThreadAudit(id: id, directory: state?.directory, stateTokens: state?.tokens,
                                    detailEvents: detail.count, unknownEvents: detail.unknown,
                                    detailTokens: detail.count > detail.unknown ? detail.tokens : nil, stateRowPresent: state != nil)
        }
    }
}
