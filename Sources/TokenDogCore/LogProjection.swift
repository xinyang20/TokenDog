import Foundation

/// Only metering fields cross the decoding boundary. Message text, tool arguments,
/// reasoning strings, blob attachments and credential-like fields have no keys here.
struct LogProjection: Decodable {
    private enum Field: String, CodingKey {
        case type, timestamp, id, cwd, title, createdAt, model, model_provider, thread_source, turn_id, thread_id, response_id
        case forked_from_id, provider, responseModel, attemptId, retryId, compactionId, limit_id, limit_name
        case payload, info, last_token_usage, total_token_usage, usage, data, header, config, message, source
        case replayState, response, chunk, rate_limits, primary, secondary, stream, credits, balance, unlimited
        case time, time0, turn, step, seq, seedLength, inputTokens, outputTokens, reasoningTokens, totalTokens
        case cacheReadTokens, cacheWriteTokens, input_tokens, output_tokens, reasoning_output_tokens, total_tokens
        case turn_token_usage, model_context_window, duration_ms, time_to_first_token_ms, contextWindow
        case cached_input_tokens, cache_read_input_tokens, cache_write_input_tokens, window_minutes, resets_at, used_percent
        case thread_settings, service_tier, subagent, thread_spawn, parent_thread_id
    }

    let fields: LogFields

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: Field.self)
        var result: LogFields = [:]
        if decoder.codingPath.isEmpty {
            let kind = try? values.decode(String.self, forKey: .type)
            if let kind, ["turn/start", "turn/end", "session/cancel"].contains(kind) {
                var marker: LogFields = ["type": kind]
                marker["time"] = try? values.decode(Int.self, forKey: .time)
                marker["seq"] = try? values.decode(Int.self, forKey: .seq)
                fields = marker
                return
            }
            if kind == "session/title" {
                let metadata = try? values.nestedContainer(keyedBy:Field.self, forKey:.data)
                var projected: LogFields = ["type":"session/title"]
                projected["time"] = try? values.decode(Int.self,forKey:.time)
                projected["data"] = (try? metadata?.decode(String.self,forKey:.title)).map { ["title":$0] }
                fields = projected
                return
            }
            guard let kind, Self.events.contains(kind) else {
                // All DSH event kinds may advance session activity. Project only
                // the wall clock from these rows, including user/tool messages.
                if let time = try? values.decode(Int.self,forKey:.time) { fields = ["type":"activity","time":time] }
                else { fields = [:] }
                return
            }
        }
        for key in values.allKeys {
            switch key {
            case .title: break
            case .payload, .info, .turn_token_usage, .last_token_usage, .total_token_usage, .usage, .data, .header,
                 .config, .message, .source, .replayState, .response, .chunk, .rate_limits, .primary, .secondary, .thread_settings, .thread_spawn:
                result[key.rawValue] = (try? values.decode(Self.self, forKey: key))?.fields
            case .subagent:
                if let agent = try? values.decode(Self.self, forKey: key) { result[key.rawValue] = agent.fields }
                else if (try? values.decode(String.self, forKey: key)) != nil { result[key.rawValue] = LogFields() }
            case .stream:
                result[key.rawValue] = (try? values.decode([Self].self, forKey: key))?.map(\.fields)
            case .type, .timestamp, .id, .cwd, .model, .model_provider, .thread_source, .turn_id, .thread_id,
                 .response_id, .forked_from_id, .parent_thread_id, .provider, .responseModel, .attemptId, .retryId, .compactionId,
                 .limit_id, .limit_name, .service_tier:
                result[key.rawValue] = try? values.decode(String.self, forKey: key)
            case .credits where decoder.codingPath.last?.stringValue == "rate_limits":
                result[key.rawValue] = (try? values.decode(Self.self, forKey: key))?.fields
            case .balance where decoder.codingPath.last?.stringValue == "credits":
                result[key.rawValue] = try? values.decode(String.self, forKey: key)
            case .unlimited:
                result[key.rawValue] = try? values.decode(Bool.self, forKey: key)
            case .used_percent:
                result[key.rawValue] = try? values.decode(Double.self, forKey: key)
            default:
                result[key.rawValue] = try? values.decode(Int.self, forKey: key)
            }
        }
        fields = result
    }

    private static let events: Set<String> = [
        "session_meta", "turn_context", "token_usage_record", "event_msg", "session", "request/header", "request/context",
        "step/start", "llm/retry-started", "assistant/message", "assistant/attempt", "compaction/summary"
    ]
}
