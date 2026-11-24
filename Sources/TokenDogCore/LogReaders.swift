import Foundation

typealias LogFields = [String: Any]

extension Dictionary where Key == String, Value == Any {
    func field(_ name: String) -> LogFields? { self[name] as? LogFields }
    func string(_ name: String) -> String? {
        guard let value = self[name] as? String, !value.isEmpty else { return nil }
        return value
    }
    func count(_ name: String) -> Int? {
        guard let number = self[name] as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
              let value = Int(number.stringValue), value >= 0 else { return nil }
        return value
    }
}

public enum LogReaders {
    public static func read(_ url: URL, source: SourceKind) throws -> [UsageEvent] {
        try readWithQuota(url, source: source).events
    }

    public static func readWithQuota(_ url: URL, source: SourceKind) throws -> (events: [UsageEvent], quotas: [CodexQuotaWindow]) {
        let result = try readWithMetadata(url, source:source)
        return (result.events, result.quotas)
    }

    public static func readWithMetadata(_ url: URL, source: SourceKind) throws -> (events:[UsageEvent], quotas:[CodexQuotaWindow], sessions:[SessionMetadata]) {
        let result = try autoreleasepool { try decodeFile(url, source:source) }
        return (result.events,result.quotas,result.sessions)
    }

    static func readCodexWindows(_ url: URL, quotasOnly: Bool) throws -> (events: [UsageEvent], quotas: [CodexQuotaWindow], latestQuota:CodexLocalQuotaSnapshot?, activity:HarnessActivity?, sessions: [SessionMetadata]) {
        let result = try autoreleasepool { try decodeFile(url, source: .codex, history: true, quotasOnly: quotasOnly) }
        return (result.events, result.quotas, result.latestQuota, result.activity, result.sessions)
    }
    static func codexLineage(_ file: URL) throws -> [SessionMetadata] {
        enum HeaderRead: Error { case finished }
        var log = CodexLog(quotasOnly: true)
        do {
            try LineStream.read(file) { data, _ in
                guard !data.allSatisfy({ $0 == 32 || $0 == 9 || $0 == 13 }) else { return }
                log.consume(try JSONDecoder().decode(LogProjection.self, from: data).fields)
                throw HeaderRead.finished
            }
        } catch HeaderRead.finished {}
        return [log.lineage].compactMap { $0 }
    }

    static func readDSH(_ url: URL) throws -> (events: [UsageEvent], sessions: [SessionMetadata], activity: HarnessActivity?) {
        let result = try autoreleasepool { try decodeFile(url, source: .dsh) }
        return (result.events, result.sessions, result.activity)
    }

    private static func decodeFile(_ url: URL, source: SourceKind, history: Bool = false, quotasOnly: Bool = false) throws -> (events:[UsageEvent], quotas:[CodexQuotaWindow], sessions:[SessionMetadata], latestQuota:CodexLocalQuotaSnapshot?, activity:HarnessActivity?) {
        guard source == .codex || source == .dsh else { throw ImportError.incompatibleFormat }
        var codex = CodexLog(quotasOnly: quotasOnly)
        var dsh = DSHLog()
        var rows = 0
        let decoder = JSONDecoder()
        try LineStream.read(url) { line, complete in
            guard let row = try? decoder.decode(LogProjection.self, from: line).fields else {
                if line.allSatisfy({ [9, 13, 32].contains($0) }) { return }
                throw complete ? ImportError.incompatibleFormat : ImportError.sourceChanged
            }
            rows += 1
            if source == .codex { codex.consume(row) } else { dsh.consume(row) }
        }
        if rows == 0 { return ([], [], [], nil, nil) }
        if source == .codex { return (try codex.finish(), history ? codex.quotaHistory : codex.quotas, [codex.lineage].compactMap { $0 }, codex.latestQuotaPacket, codex.activity) }
        return (try dsh.finish(), [], dsh.metadata(), nil, dsh.activity)
    }
}
