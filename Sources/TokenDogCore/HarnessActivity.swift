import Foundation

/// An explicit task boundary or a recent metering observation from one local session.
public struct HarnessActivity: Equatable, Sendable {
    public enum Phase: Sendable { case running, request, ended }
    public let source: SourceKind
    public let sessionID: String
    public let observedAt: Date
    public let phase: Phase
    public let speed: Double?
    public let recentThroughput: Double?

    public init(source: SourceKind, sessionID: String, observedAt: Date, phase: Phase, speed: Double? = nil,
                recentThroughput: Double? = nil) {
        self.source = source
        self.sessionID = sessionID
        self.observedAt = observedAt
        self.phase = phase
        self.speed = speed.flatMap { $0.isFinite && $0 >= 0 ? $0 : nil }
        self.recentThroughput = recentThroughput
    }

    /// SQLite readers for these three sources store request start time in the ledger.
    /// Their duration places a completed output measurement on the right clock.
    static func meteredAt(_ event: UsageEvent) -> Date? {
        guard let time = event.timestamp else { return nil }
        if [.openCode, .devinCLI, .zcode].contains(event.source), let ms = event.durationMS, ms.isFinite, ms > 0 {
            return time.addingTimeInterval(ms / 1000)
        }
        return time
    }

    static func recentRequests(_ events: [UsageEvent], now: Date) -> [Self] {
        let since = now.addingTimeInterval(-45)
        let recent = events.compactMap { event -> (date: Date, event: UsageEvent)? in
            guard let time = meteredAt(event), time >= since, time <= now else { return nil }
            return (time, event)
        }
        return Dictionary(grouping: recent, by: { $0.event.sessionID }).values.compactMap { group in
            guard let last = group.max(by: { ($0.date, $0.event.id) < ($1.date, $1.event.id) }) else { return nil }
            let first = group.filter { $0.event.output != nil }.map(\.date).min()
            var throughput: Double?
            if let first, last.event.output != nil, last.date.timeIntervalSince(first) >= 1 {
                let delta = group.filter { $0.date > first }
                if delta.allSatisfy({ $0.event.output != nil }) {
                    throughput = delta.reduce(0.0) { $0 + Double($1.event.output ?? 0) } / last.date.timeIntervalSince(first)
                }
            }
            let e = last.event
            let rate = e.durationMS.flatMap { ms in ms > 0 ? e.output.map { Double($0) * 1000 / ms } : nil }
            return Self(source: e.source, sessionID: e.sessionID, observedAt: last.date, phase: .request,
                        speed: e.reportedSpeed ?? rate, recentThroughput: throughput)
        }
    }
}
