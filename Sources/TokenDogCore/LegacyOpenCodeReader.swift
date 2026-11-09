import Foundation

enum LegacyOpenCodeReader {
    static func read(_ file: URL) throws -> [UsageEvent] {
        guard let message = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? LogFields,
              let role = message.string("role") else { throw ImportError.incompatibleFormat }
        guard role == "assistant", let tokens = message.field("tokens") else { return [] }
        guard let id = message.string("id"), let session = message.string("sessionID") else { throw ImportError.incompatibleFormat }
        let times = message.field("time")
        let start = times?.count("created"), end = times?.count("completed")
        let duration = start.flatMap { s in end.flatMap { $0 > s ? Double($0 - s) : nil } }
        let reasoning = tokens.count("reasoning")
        let output = tokens.count("output").flatMap { count -> Int? in
            let (sum, overflow) = count.addingReportingOverflow(reasoning ?? 0)
            return overflow ? nil : sum
        }
        let outcome: RequestOutcome?
        if let error = message.field("error") {
            outcome = ["MessageAbortedError", "AbortError"].contains(error.string("name") ?? "") ? .cancelled : .failed
        } else {
            outcome = ["stop", "tool-calls", "length"].contains(message.string("finish") ?? "") ? .completed : nil
        }
        return [UsageEvent(id: id, source: .openCode, sessionID: session,
                           project: message.field("path")?.string("root") ?? message.field("path")?.string("cwd"),
                           model: message.string("modelID"), provider: message.string("providerID"),
                           timestamp: start.map { Date(timeIntervalSince1970: Double($0) / 1000) },
                           input: tokens.count("input"), output: output, cacheRead: tokens.field("cache")?.count("read"),
                           cacheWrite: tokens.field("cache")?.count("write"), reasoning: reasoning,
                           reportedTotal: tokens.count("total"), durationMS: duration, outcome: outcome)]
    }
}
