import Foundation
import TokenDogCore

/// Deduplicate observations across incremental scans. A session's first observation is the
/// time baseline; subsequent observations carry the output produced since that baseline.
struct MenuOutputRates {
    struct Session: Hashable {
        let source: SourceKind
        let id: String
    }
    struct Rate: Equatable {
        let value: Double
        let date: Date
    }
    private var samples: [Session: [String: HarnessActivity.OutputReading]] = [:]
    private var boundaries: [Session: Date] = [:]

    mutating func receive(source: SourceKind, output: [String: [HarnessActivity.OutputReading]],
                          boundaries incoming: [String: Date], now: Date) {
        for (id, boundary) in incoming {
            let session = Session(source: source, id: id)
            boundaries[session] = max(boundaries[session] ?? .distantPast, boundary)
        }
        for (id, group) in output {
            let session = Session(source: source, id: id)
            for sample in group { samples[session, default: [:]][sample.id] = sample }
        }
        prune(at: now)
    }

    mutating func replaceCursor(with output: [String: [HarnessActivity.OutputReading]], now: Date) {
        discard(.cursor)
        receive(source: .cursor, output: output, boundaries: [:], now: now)
    }

    mutating func discard(_ source: SourceKind) {
        samples = samples.filter { $0.key.source != source }
        boundaries = boundaries.filter { $0.key.source != source }
    }

    mutating func prune(at now: Date) {
        let cutoff = now.addingTimeInterval(-45)
        boundaries = boundaries.filter { $0.value > cutoff }
        for session in Array(samples.keys) {
            let start = max(cutoff, boundaries[session] ?? .distantPast)
            let valid = samples[session, default: [:]].filter { $0.value.date > start && $0.value.date <= now }
            samples[session] = valid.isEmpty ? nil : valid
        }
    }

    var nextExpiry: Date? {
        let oldest = samples.values.compactMap { $0.values.map(\.date).min() }.min()
        return oldest.map { $0.addingTimeInterval(45) }
    }

    func latestBySource() -> [SourceKind: Rate] {
        var result: [SourceKind: Rate] = [:]
        for (session, group) in samples {
            let ordered = group.values.sorted { ($0.date, $0.id) < ($1.date, $1.id) }
            // A missing measurement interrupts the interval. A later valid pair can start a new one.
            let valid = ordered.reversed().prefix { ($0.tokens ?? -1) >= 0 }
            guard let end = valid.first?.date, let start = valid.last?.date, end > start else { continue }
            let delta = valid.filter { $0.date > start }.reduce(0.0) { $0 + Double($1.tokens ?? 0) }
            let candidate = Rate(value: delta / end.timeIntervalSince(start), date: end)
            if let existing = result[session.source], existing.date >= end { continue }
            result[session.source] = candidate
        }
        return result
    }
}
