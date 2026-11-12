import Foundation

public struct SessionPerformance: Sendable {
    public let events: Int
    public let timedEvents: Int
    public let outputPerSecond: Double?
    public let tokensPerMinute: Double?
    public let firstTokenMedianMS: Double?
    public let reportedMedianSpeed: Double?
    public let firstTokenSamples: Int
    public let nativeSamples: Int
    public let observedOutputPerSecond: Double?
    public let observedSeconds: Double?
}

extension TokenDogService {
    public nonisolated func sessionPerformance(source: SourceKind, id: String) async throws -> SessionPerformance {
        try await queryWorker.perform { try $0.sessionPerformance(source: source, id: id) }
    }
}

extension UsageLedger {
    public func sessionPerformance(source: SourceKind, id: String) throws -> SessionPerformance {
        try read {
            let statement = try readDB.statement("""
                WITH observations AS MATERIALIZED (
                    SELECT output,total,duration_ms,first_token_ms,reported_speed,
                        CASE WHEN source IN ('openCode','devinCLI','zcode') AND duration_ms>0
                             THEN event_time+duration_ms/1000.0 ELSE event_time END AS observed
                    FROM event_facts
                    WHERE source=? AND session_id=?
                ), covered AS (
                    SELECT min(observed) AS first_sample,max(observed) AS hi FROM observations WHERE output IS NOT NULL
                ), bounds AS (
                    SELECT CASE WHEN s.started_at < c.first_sample THEN s.started_at ELSE c.first_sample END AS lo, c.hi
                    FROM covered c LEFT JOIN sessions s ON s.source=? AND s.id=?
                ), first_tokens AS (
                    SELECT first_token_ms AS x, row_number() OVER (ORDER BY first_token_ms) AS n, count(*) OVER () AS c
                    FROM observations WHERE first_token_ms>=0
                ), native AS (
                    SELECT reported_speed AS x, row_number() OVER (ORDER BY reported_speed) AS n, count(*) OVER () AS c
                    FROM observations WHERE reported_speed>=0
                )
                SELECT count(*), count(*) FILTER (WHERE duration_ms>0 AND output>=0),
                    1000.0*sum(output) FILTER (WHERE duration_ms>0 AND output>=0)
                       / sum(duration_ms) FILTER (WHERE duration_ms>0 AND output>=0),
                    60000.0*sum(total) FILTER (WHERE duration_ms>0 AND total>=0)
                       / sum(duration_ms) FILTER (WHERE duration_ms>0 AND total>=0),
                    (SELECT avg(x) FROM first_tokens WHERE n IN ((c+1)/2,(c+2)/2)),
                    (SELECT avg(x) FROM native WHERE n IN ((c+1)/2,(c+2)/2)),
                    count(*) FILTER (WHERE first_token_ms>=0), count(*) FILTER (WHERE reported_speed>=0),
                    (SELECT CASE WHEN count(*)=count(output) THEN 1.0*sum(output)/(hi-lo) END
                       FROM observations,bounds WHERE observed>lo AND observed<=hi),
                    (SELECT hi-lo FROM bounds WHERE hi>lo)
                FROM observations
                """, [.text(source.rawValue), .text(id), .text(source.rawValue), .text(id)])
            _ = try statement.next()
            return SessionPerformance(events: statement.integer(0) ?? 0, timedEvents: statement.integer(1) ?? 0,
                outputPerSecond: statement.real(2), tokensPerMinute: statement.real(3),
                firstTokenMedianMS: statement.real(4), reportedMedianSpeed: statement.real(5),
                firstTokenSamples: statement.integer(6) ?? 0, nativeSamples: statement.integer(7) ?? 0,
                observedOutputPerSecond: source == .droid ? nil : statement.real(8), observedSeconds: source == .droid ? nil : statement.real(9))
        }
    }
}
