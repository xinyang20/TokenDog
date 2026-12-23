import Foundation

/// Persistent values are independent of the language used to present a report.
enum LedgerVocabulary {
    static let reasons = [
        "missing_model": "缺模型", "missing_time": "缺请求时间",
        "unreported_review_model": "自动审查未报告实际模型", "wrong_channel": "价目与计费渠道不符",
        "unresolved_route": "路由记录缺少实际模型或适用单价",
        "unverified_preview_rate": "预览模型当期单价未核实", "unverified_public_rate": "未核实该模型的每 token 公开单价",
        "missing_rate": "缺该模型与渠道的适用价目", "incomplete_droid": "Factory 累计分项或总数不完整",
        "rate_boundary": "观测区间跨越价目生效时间", "hour_boundary": "跨小时汇总缺少分时计价明细",
        "invalid_io": "缺有效输入或输出计数", "missing_cache_read": "缺缓存读取计数",
        "missing_cache_write": "缺缓存写入计数", "invalid_cache": "缓存计数无效",
        "inconsistent_total": "分项之和与来源总数不符", "missing_context_tier": "汇总记录缺少单次上下文档位",
        "missing_write_rate": "缺适用的缓存写入单价或时长", "missing_read_rate": "缺缓存读取单价",
        "unpriced_fast_mode": "快速模式单价未收录", "unknown_service_tier": "未识别的服务档位"
    ]
    static let channels = [
        "google_ai_pro": "Google AI Pro",
        "codex_credits": "Codex Credits（推定）",
        "glm_cn_coding": "GLM 国内 Coding Plan", "glm_cn_start": "GLM 国内 Start Plan",
        "glm_global_coding": "GLM 国际 Coding Plan", "opencode_go": "OpenCode Go", "deepseek_api": "DeepSeek API",
        "cursor": "Cursor（套餐代际以额度页为准）", "factory_unconfirmed": "Factory Droid（计费池待确认）",
        "devin": "Devin", "claude_unconfirmed": "Claude（订阅或 API 待确认）",
        "claude_third_party": "Claude 第三方推理服务", "openai_unconfirmed": "OpenAI（付费渠道待确认）", "unknown": "渠道未知", "other": "其他渠道"
    ]
    static let tiers = [
        "official": "官方价目", "manual": "自定义", "free": "免费模型", "public_litellm": "公开价目 · LiteLLM",
        "public_modelsdev": "公开价目 · models.dev", "public_openrouter": "公开价目 · OpenRouter",
        "official_cache_5m": "官方价目 · 缓存写入按默认 5 分钟估算",
        "official_cache_30m": "官方价目 · 缓存写入按默认 30 分钟估算",
        "official_base_context": "官方价目 · 汇总记录按基础上下文档估算",
        "official_fast_2x": "官方价目 · 快速模式按标准价 2 倍推算",
        "official_cache_5m_fast_2x": "官方价目 · 缓存写入按默认 5 分钟估算 · 快速模式按标准价 2 倍推算",
        "official_cache_30m_fast_2x": "官方价目 · 缓存写入按默认 30 分钟估算 · 快速模式按标准价 2 倍推算",
        "manual_fast_2x": "自定义 · 快速模式按标准价 2 倍推算",
        "public_litellm_fast_2x": "公开价目 · LiteLLM · 快速模式按标准价 2 倍推算",
        "public_modelsdev_fast_2x": "公开价目 · models.dev · 快速模式按标准价 2 倍推算",
        "public_openrouter_fast_2x": "公开价目 · OpenRouter · 快速模式按标准价 2 倍推算",
        "official_unrecorded_write": "官方价目 · 缓存写入未记录，按 0 估算",
        "manual_unrecorded_write": "自定义 · 缓存写入未记录，按 0 估算",
        "public_litellm_unrecorded_write": "公开价目 · LiteLLM · 缓存写入未记录，按 0 估算",
        "public_modelsdev_unrecorded_write": "公开价目 · models.dev · 缓存写入未记录，按 0 估算",
        "public_openrouter_unrecorded_write": "公开价目 · OpenRouter · 缓存写入未记录，按 0 估算"
    ]
    static let reasonCodes = invert(reasons), channelCodes = invert(channels), tierCodes = invert(tiers)
    static func invert(_ mapping: [String: String]) -> [String: String] {
        Dictionary(uniqueKeysWithValues: mapping.map { ($1, $0) })
    }
    static func reasonLabel(_ value: String) -> String { reasons[value] ?? value }
    static func channelLabel(_ value: String) -> String { channels[value] ?? value }
    static func tierLabel(_ value: String) -> String { tiers[value] ?? value }
}
