import Foundation

public enum SourceKind: String, CaseIterable, Codable, Sendable {
    case codex, dsh, devinCLI, devinDesktop, openCode, zcode, cursor, droid, claude, antigravity

    /// Reporting uses one tool identity while ingestion and session lookups retain their source.
    public var tool: Self { self == .devinDesktop ? .devinCLI : self }
    public static let tools = allCases.filter { $0 == $0.tool }
    public var toolSources: [Self] { Self.allCases.filter { $0.tool == tool } }

    public var sourceLabel: String {
        switch self {
        case .devinCLI: "Devin CLI"
        case .devinDesktop: "Devin Desktop"
        default: label
        }
    }

    public var label: String {
        switch self {
        case .antigravity: "Antigravity"
        case .droid: "Factory Droid"
        case .claude: "Claude Code"
        case .codex: "Codex"
        case .dsh: "DeepSeek Harness"
        case .devinCLI, .devinDesktop: "Devin"
        case .openCode: "OpenCode"
        case .zcode: "ZCode"
        case .cursor: "Cursor"
        }
    }
}

public enum RequestOutcome: String, Codable, Sendable {
    case completed, failed, cancelled

    static func reported(_ value: String?) -> Self? {
        switch value?.lowercased() {
        case "success", "succeeded", "completed": .completed
        case "failed", "error": .failed
        case "cancelled", "canceled", "aborted": .cancelled
        default: nil
        }
    }
}

/// input is uncached input. reasoning is a subset of output and is never added twice.
public struct UsageEvent: Identifiable, Codable, Equatable, Sendable {
    public let id: String
    public let source: SourceKind
    public let sessionID: String
    public let project: String?
    public let model: String?
    public let provider: String?
    public let timestamp: Date?
    public internal(set) var input: Int?
    public let output: Int?
    public let cacheRead: Int?
    public let cacheWrite: Int?
    public let reasoning: Int?
    public let reportedTotal: Int?
    public internal(set) var durationMS: Double?
    public internal(set) var firstTokenMS: Double?
    public let reportedSpeed: Double?
    public let outcome: RequestOutcome?
    public internal(set) var contextTokens: Int?
    public internal(set) var contextWindow: Int?
    var inferredCodexCredits: Bool?
    public internal(set) var turnOutputTokens: Int?
    public internal(set) var turnDurationMS: Int?
    public internal(set) var turnFirstTokenMS: Int?

    public init(id: String, source: SourceKind, sessionID: String, project: String? = nil,
                model: String? = nil, provider: String? = nil, timestamp: Date? = nil,
                input: Int? = nil, output: Int? = nil, cacheRead: Int? = nil, cacheWrite: Int? = nil,
                reasoning: Int? = nil, reportedTotal: Int? = nil, durationMS: Double? = nil,
                firstTokenMS: Double? = nil, reportedSpeed: Double? = nil,
                contextTokens: Int? = nil, contextWindow: Int? = nil, turnDurationMS: Int? = nil, turnFirstTokenMS: Int? = nil, turnOutputTokens: Int? = nil, outcome: RequestOutcome? = nil,
                factoryCredits: Double? = nil, observationStart: Date? = nil, observationEnd: Date? = nil,
                cacheWrite1h: Int? = nil, serviceMode: String? = nil) {
        self.id = id
        self.source = source
        self.sessionID = sessionID
        self.project = project
        self.model = model
        self.provider = provider
        self.timestamp = timestamp
        self.input = input
        self.output = output
        self.cacheRead = cacheRead
        self.cacheWrite = cacheWrite
        self.reasoning = reasoning
        self.reportedTotal = reportedTotal
        self.durationMS = durationMS
        self.firstTokenMS = firstTokenMS
        self.reportedSpeed = reportedSpeed
        self.contextTokens = contextTokens.flatMap { $0 >= 0 ? $0 : nil }
        self.contextWindow = contextWindow.flatMap { $0 > 0 ? $0 : nil }
        self.turnDurationMS = turnDurationMS
        self.turnFirstTokenMS = turnFirstTokenMS
        self.turnOutputTokens = turnOutputTokens
        self.outcome = outcome
        self.factoryCredits = factoryCredits
        self.observationStart = observationStart
        self.observationEnd = observationEnd
        self.cacheWrite1h = cacheWrite1h
        self.serviceMode = serviceMode
    }

    public internal(set) var factoryCredits: Double?
    public internal(set) var observationStart: Date?
    public internal(set) var observationEnd: Date?
    /// Claude Code reports the one-hour share of cache writes; nil means the split is unknown.
    public internal(set) var cacheWrite1h: Int?
    /// Premium modes that change the tariff: Claude "fast" or "us", Codex "fast" or "ultrafast".
    public internal(set) var serviceMode: String?
    public var isDroidAggregate: Bool { source == .droid }

    // The common ledger includes reasoning in output. Only fold the separate
    // Droid lane when all five source lanes reconcile to this observation.
    var outputIncludingReasoning: Int? {
        guard isDroidAggregate, let reportedTotal, let reasoning, reasoning > 0,
              DroidMeter.sum([input, output, cacheRead, cacheWrite, reasoning]) == reportedTotal else { return output }
        return DroidMeter.sum([output, reasoning])
    }

    public var total: Int? {
        if let reportedTotal { return reportedTotal >= 0 ? reportedTotal : nil }
        if isDroidAggregate { return nil }
        guard let input, let output else { return nil }
        var total = 0
        for count in [input, output, cacheRead ?? 0, cacheWrite ?? 0] {
            let (sum, overflow) = total.addingReportingOverflow(count)
            guard count >= 0, !overflow else { return nil }
            total = sum
        }
        return total
    }

    /// The total prompt includes uncached input and both cache lanes. A reported total
    /// can establish the missing lanes when its difference from output is consistent.
    public var promptTokens: Int? {
        if isDroidAggregate && reportedTotal == nil { return nil }
        guard let input, input >= 0 else { return nil }
        let lanes = [input, cacheRead ?? 0, cacheWrite ?? 0]
        var known = 0
        for lane in lanes {
            let (next, overflow) = known.addingReportingOverflow(lane)
            guard lane >= 0, !overflow else { return nil }
            known = next
        }
        if let reportedTotal, let output, output >= 0, reportedTotal >= output {
            let prompt = reportedTotal - output
            guard prompt >= known, cacheRead == nil || cacheWrite == nil || prompt == known else { return nil }
            return prompt
        }
        return cacheRead != nil && cacheWrite != nil ? known : nil
    }

    public var cacheHitRatio: Double? {
        guard let cacheRead, cacheRead >= 0, let promptTokens, promptTokens > 0, cacheRead <= promptTokens else { return nil }
        return Double(cacheRead) / Double(promptTokens)
    }
    public var outputRate: Double? {
        if let reportedSpeed, reportedSpeed.isFinite, reportedSpeed >= 0 { return reportedSpeed }
        guard let output, output >= 0, let durationMS, durationMS.isFinite, durationMS > 0 else { return nil }
        return Double(output) * 1000 / durationMS
    }

    public var turnOutputRate: Double? {
        guard let turnOutputTokens, turnOutputTokens >= 0, let turnDurationMS, turnDurationMS > 0 else { return nil }
        return Double(turnOutputTokens) * 1000 / Double(turnDurationMS)
    }

    public var generationRate: Double? {
        guard let output, output > 0, let durationMS, durationMS.isFinite,
              let firstTokenMS, firstTokenMS.isFinite, firstTokenMS >= 0,
              durationMS > firstTokenMS else { return nil }
        return Double(output) * 1000 / (durationMS - firstTokenMS)
    }

    public var displayCurrency: String? { Self.displayCurrency(source: source, channel: billingChannelCode) }

    public static func displayCurrency(source: SourceKind, channel: String) -> String? {
        let code = LedgerVocabulary.channelCodes[channel] ?? channel
        if code == "opencode_go" { return "USD" }
        if source == .zcode || code == "deepseek_api" { return "CNY" }
        if [.codex,.cursor,.devinCLI,.devinDesktop,.droid,.openCode,.claude].contains(source) { return "USD" }
        return nil
    }

    /// Billing attribution uses the recorded route, never the served model's name.
    public var billingChannelLabel: String { LedgerVocabulary.channelLabel(billingChannelCode) }
    /// ZCode seeds the personal provider ID from the selected template and numbers
    /// additional instances from 2. Keep the original provider on the event.
    var billingProvider: String? {
        let id = provider?.lowercased()
        if source == .zcode, let id, id.hasPrefix("opencode-go-"),
           id.range(of: #"^opencode-go-(chat|messages|responses)(-([2-9]|[1-9][0-9]+))?\z"#, options: .regularExpression) != nil {
            return "opencode-go"
        }
        return id
    }

    public var billingChannelCode: String {
        switch (source, billingProvider) {
        case (.antigravity, "google-ai-pro"): "google_ai_pro"
        case (.zcode, "account:bigmodel-individual-coding-plan"): "glm_cn_coding"
        case (.zcode, "account:bigmodel-start-plan"): "glm_cn_start"
        case (.openCode, "opencode-go"), (.dsh, "opencode-go"), (.zcode, "opencode-go"): "opencode_go"
        case (.openCode, "zai-coding-plan"): "glm_global_coding"
        case (.openCode, "zhipuai-coding-plan"): "glm_cn_coding"
        case (.openCode, "deepseek"), (.dsh, "deepseek"): "deepseek_api"
        case (.cursor, _): "cursor"
        case (.droid, _): "factory_unconfirmed"
        case (.devinCLI, _), (.devinDesktop, _): "devin"
        case (.claude, "third-party"): "claude_third_party"
        case (.claude, "anthropic"): "claude_unconfirmed"
        case (.codex, _) where inferredCodexCredits == true: "codex_credits"
        case (.codex, "openai"): "openai_unconfirmed"
        case (_, nil), (_, ""): "unknown"
        default: "other"
        }
    }
}

public struct LocalSource: Identifiable, Equatable, Sendable {
    public let kind: SourceKind
    public let url: URL
    public var id: SourceKind { kind }
    public init(kind: SourceKind, url: URL) { self.kind = kind; self.url = url }
}

public struct ScanReport: Sendable {
    public internal(set) var activity: [String: HarnessActivity] = [:]
    public private(set) var recentOutput: [String: [HarnessActivity.OutputReading]] = [:]
    public private(set) var taskBoundaries: [String: Date] = [:]
    mutating func observed(_ sample: HarnessActivity, collectOutput: Bool) {
        if collectOutput {
            if !sample.readings.isEmpty { recentOutput[sample.sessionID, default: []].append(contentsOf: sample.readings) }
            if let boundary = sample.taskBoundary {
                taskBoundaries[sample.sessionID] = max(taskBoundaries[sample.sessionID] ?? .distantPast, boundary)
            }
        }
        if let old = activity[sample.sessionID], old.observedAt > sample.observedAt { return }
        activity[sample.sessionID] = sample
    }
    public var filesRead = 0
    public var filesSkipped = 0
    public var imported = 0
    public var missingPreviouslySeen = 0
    public var counterConflicts = 0
    public var filesFailed = 0
    public var firstFailure: String?
}

public enum ImportError: LocalizedError {
    case noSource, incompatibleFormat, unreadable, sourceChanged

    public var errorDescription: String? {
        switch self {
        case .noSource: String(localized: "未找到此来源的数据文件", bundle: .module)
        case .incompatibleFormat: String(localized: "未识别的数据格式", bundle: .module)
        case .unreadable: String(localized: "没有权限读取来源或文件不可读", bundle: .module)
        case .sourceChanged: String(localized: "来源仍在写入，将在下次刷新时重新读取", bundle: .module)
        }
    }
}
