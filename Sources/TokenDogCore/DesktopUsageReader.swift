import Foundation

enum DesktopUsageReader {
    static func read(_ url: URL) throws -> [UsageEvent] {
        let session = url.deletingPathExtension().lastPathComponent
        var legacy: [UsageEvent] = []
        var input: Int?, output: Int?, read: Int?, write: Int?, model: String?
        var canonical = false
        var line = 0
        try LineStream.read(url) { bytes, terminated in
            line += 1
            guard let event = try? JSONSerialization.jsonObject(with: bytes) as? LogFields else {
                if terminated { throw ImportError.incompatibleFormat }
                return
            }
            guard let notification = event.field("notification"),
                  notification.string("sessionUpdate") == "usage_update" else { return }
            if let meta = notification.field("_meta") {
                let nextInput = meta.count("cognition.ai/inputTokens")
                let nextRead = meta.count("cognition.ai/cachedReadTokens")
                let nextWrite = meta.count("cognition.ai/cachedWriteTokens")
                let stepOutput = meta.count("cognition.ai/outputTokens")
                if [nextInput, nextRead, nextWrite, stepOutput].contains(where: { $0 != nil }) {
                    canonical = true
                    input = nextInput ?? input
                    read = nextRead ?? read
                    write = nextWrite ?? write
                    if let stepOutput {
                        let (sum, overflow) = (output ?? 0).addingReportingOverflow(stepOutput)
                        guard !overflow else { throw ImportError.incompatibleFormat }
                        output = sum
                    }
                    model = model ?? meta.string("cognition.ai/model")
                    return
                }
            }
            guard let metrics = notification.field("metadata") ?? notification.field("content")?.field("metadata") else { return }
            let input = metrics.count("input_tokens"), output = metrics.count("output_tokens")
            guard input != nil || output != nil else { return }
            legacy.append(UsageEvent(id: "\(session)/\(line)", source: .devinDesktop, sessionID: session,
                                     model: metrics.string("generation_model"),
                                     timestamp: CursorReader.date(metrics["created_at"] ?? notification["timestamp"]),
                                     input: input, output: output, cacheRead: metrics.count("cache_read_tokens"),
                                     cacheWrite: metrics.count("cache_creation_tokens")))
        }
        guard canonical else { return legacy }
        // This is a session aggregate, so it cannot be assigned to the final update's hour.
        let exclusive = input.flatMap { value in read.map { value >= $0 ? value - $0 : nil } ?? value }
        return [UsageEvent(id: "\(session)/usage", source: .devinDesktop, sessionID: session, model: model,
                           input: exclusive, output: output, cacheRead: read, cacheWrite: write)]
    }
}
