import Foundation

public enum SourceKind: String, CaseIterable, Codable, Sendable {
    case codex, dsh, devinCLI, devinDesktop, openCode, zcode, cursor

    public var label: String {
        switch self {
        case .codex: "Codex"
        case .dsh: "DeepSeek Harness"
        case .devinCLI: "Devin CLI"
        case .devinDesktop: "Devin Desktop"
        case .openCode: "OpenCode"
        case .zcode: "ZCode"
        case .cursor: "Cursor"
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
    public let input: Int?
    public let output: Int?
    public let cacheRead: Int?
    public let cacheWrite: Int?
    public let reasoning: Int?
    public let reportedTotal: Int?
    public let durationMS: Double?
    public let firstTokenMS: Double?
    public let reportedSpeed: Double?

    public init(id: String, source: SourceKind, sessionID: String, project: String? = nil,
                model: String? = nil, provider: String? = nil, timestamp: Date? = nil,
                input: Int? = nil, output: Int? = nil, cacheRead: Int? = nil, cacheWrite: Int? = nil,
                reasoning: Int? = nil, reportedTotal: Int? = nil, durationMS: Double? = nil,
                firstTokenMS: Double? = nil, reportedSpeed: Double? = nil) {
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
    }

    public var total: Int? {
        if let reportedTotal { return reportedTotal >= 0 ? reportedTotal : nil }
        guard let input, let output else { return nil }
        var total = 0
        for count in [input, output, cacheRead ?? 0, cacheWrite ?? 0] {
            let (sum, overflow) = total.addingReportingOverflow(count)
            guard count >= 0, !overflow else { return nil }
            total = sum
        }
        return total
    }

    /// Billing attribution uses the recorded route, never the served model's name.
    public var billingChannelLabel: String {
        switch (source, provider?.lowercased()) {
        case (.zcode, "account:bigmodel-individual-coding-plan"): "GLM 国内 Coding Plan"
        case (.zcode, "account:bigmodel-start-plan"): "GLM 国内 Start Plan"
        case (.openCode, "opencode-go"), (.dsh, "opencode-go"): "OpenCode Go"
        case (.openCode, "zai-coding-plan"): "GLM 国际 Coding Plan"
        case (.openCode, "zhipuai-coding-plan"): "GLM 国内 Coding Plan"
        case (.openCode, "deepseek"), (.dsh, "deepseek"): "DeepSeek API"
        case (.cursor, _): "Cursor（套餐代际以额度页为准）"
        case (.devinCLI, _), (.devinDesktop, _): "Devin"
        case (.codex, "openai"): "OpenAI（付费渠道待确认）"
        case (_, nil), (_, ""): "渠道未知"
        default: "其他渠道"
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
    mutating func observed(_ sample: HarnessActivity) {
        if let old = activity[sample.sessionID], old.observedAt > sample.observedAt { return }
        activity[sample.sessionID] = sample
    }
    public var filesRead = 0
    public var filesSkipped = 0
    public var imported = 0
    public var missingPreviouslySeen = 0
    public var filesFailed = 0
    public var firstFailure: String?
}

public enum ImportError: LocalizedError {
    case noSource, incompatibleFormat, unreadable, sourceChanged

    public var errorDescription: String? {
        switch self {
        case .noSource: "未找到此来源的数据文件"
        case .incompatibleFormat: "未识别的数据格式"
        case .unreadable: "没有权限读取来源或文件不可读"
        case .sourceChanged: "来源仍在写入，将在下次刷新时重新读取"
        }
    }
}
