import Foundation

public struct LedgerChoice: Sendable, Identifiable {
    public let key: String
    public let displayName: String
    public let lastActive: Date?
    public var id: String { key }
}

enum CodexReview {
    static func matches(_ model: String?) -> Bool {
        guard let model, model.localizedCaseInsensitiveContains("codex-auto-review") else { return false }
        return PriceBook.canonicalModel(model) == "codex-auto-review"
    }
}

// Model families are used only for filtering. The ledger retains the original model IDs.
public enum FilterModel {
    public static func family(_ model: String) -> String {
        let efforts: Set<Substring> = ["thinking", "minimal", "low", "medium", "high", "xhigh", "max"]
        var parts = model.split(separator: "-", omittingEmptySubsequences: false)
        let fast = parts.last == "fast"
        if fast { parts.removeLast() }
        while parts.count > 1, let last = parts.last, efforts.contains(last) { parts.removeLast() }
        if fast { parts.append("fast") }
        return parts.joined(separator: "-")
    }

    public static func vendor(_ family: String) -> String {
        let name = family.lowercased().replacingOccurrences(of: "custom:", with: "")
            .split(separator: "/").last.map(String.init) ?? family
        switch name {
        case _ where name.hasPrefix("gpt-") || name.hasPrefix("codex-") || ["o1","o3","o4"].contains(String(name.prefix(2))): return "OpenAI"
        case _ where name.hasPrefix("claude-"): return "Anthropic"
        case _ where name.hasPrefix("grok-") || name.hasPrefix("cursor-grok-"): return "xAI"
        case _ where name.hasPrefix("gemini-") || name.hasPrefix("gemma-"): return "Google"
        case _ where name.hasPrefix("deepseek-"): return "DeepSeek"
        case _ where name.hasPrefix("glm-"): return "智谱"
        case _ where name.hasPrefix("qwen"): return "阿里巴巴"
        case _ where name.hasPrefix("mimo-"): return "小米"
        case _ where name.hasPrefix("minimax-"): return "MiniMax"
        case _ where name.hasPrefix("composer-") || name == "cursor auto": return "Cursor"
        case _ where name.hasPrefix("swe-"): return "Cognition"
        default: return "其他"
        }
    }
}
