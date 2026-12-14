import Foundation

/// 思考强度（§6.1 的 chip）：`off` 显式关掉，其余映射 `reasoning_effort`。
///
/// 两个必须记住的坑（官方 Thinking Mode 文档）：
/// 1. **thinking 默认是开的**，默认 effort `high` —— 想关必须显式 `{"thinking":{"type":"disabled"}}`；
/// 2. thinking 下 `temperature` / `presence_penalty` / `frequency_penalty` **被忽略且不报错**，
///    稳定性只能靠 `response_format` + 校验，不靠调温度。
public enum ThinkingLevel: String, CaseIterable, Sendable {
    case off
    case low
    case high
    case max

    public var displayName: String {
        switch self {
        case .off: return "关"
        case .low: return "低"
        case .high: return "高"
        case .max: return "最高"
        }
    }

    var effort: String? {
        switch self {
        case .off: return nil
        case .low: return "low"
        case .high: return "high"
        case .max: return "max"
        }
    }
}

public struct ChatMessage: Hashable, Sendable {
    public enum Role: String, Sendable {
        case system
        case user
        case assistant
    }

    public var role: Role
    public var content: String

    public init(role: Role, content: String) {
        self.role = role
        self.content = content
    }
}

/// 计费读数**直接取服务端 `usage`**，不自己估 token（§6.2）。
public struct ChatUsage: Hashable, Sendable {
    public var promptTokens: Int
    public var completionTokens: Int
    /// 命中前缀缓存的输入 token —— 按命中价算，不能拿未命中价乘总数（会虚高 5 倍）
    public var cachedPromptTokens: Int

    public init(promptTokens: Int, completionTokens: Int, cachedPromptTokens: Int = 0) {
        self.promptTokens = promptTokens
        self.completionTokens = completionTokens
        self.cachedPromptTokens = cachedPromptTokens
    }

    public static let zero = ChatUsage(promptTokens: 0, completionTokens: 0)

    public static func + (lhs: ChatUsage, rhs: ChatUsage) -> ChatUsage {
        ChatUsage(promptTokens: lhs.promptTokens + rhs.promptTokens,
                  completionTokens: lhs.completionTokens + rhs.completionTokens,
                  cachedPromptTokens: lhs.cachedPromptTokens + rhs.cachedPromptTokens)
    }
}

public struct ChatReply: Hashable, Sendable {
    public var content: String
    /// thinking 的思考过程。P2 只用来在右栏显示"它在想什么"，不落盘。
    public var reasoning: String?
    public var usage: ChatUsage
    public var model: String?
}

/// `POST /chat/completions`（OpenAI 兼容形状，§4.1）。
public struct ChatClient {
    public struct Options: Sendable {
        public var model: String
        public var thinking: ThinkingLevel
        /// 要 JSON 的调用才开 `response_format: json_object`
        public var jsonObject: Bool
        public var maxTokens: Int?

        public init(model: String = DeepSeekClient.Model.flash.rawValue,
                    thinking: ThinkingLevel = .high,
                    jsonObject: Bool = false,
                    maxTokens: Int? = nil) {
            self.model = model
            self.thinking = thinking
            self.jsonObject = jsonObject
            self.maxTokens = maxTokens
        }
    }

    private let transport: ToolsTransport

    public init(key: String,
                http: HTTPClient = URLSessionHTTPClient(),
                baseURL: URL = DeepSeekClient.baseURL,
                policy: RetryPolicy = .standard) {
        transport = ToolsTransport(key: key, http: http, baseURL: baseURL, policy: policy)
    }

    public func complete(_ messages: [ChatMessage], options: Options) async throws -> ChatReply {
        struct Body: Encodable {
            struct Thinking: Encodable {
                let type: String
            }
            struct ResponseFormat: Encodable {
                let type: String
            }
            struct Message: Encodable {
                let role: String
                let content: String
            }

            let model: String
            let messages: [Message]
            let stream: Bool
            let thinking: Thinking
            let reasoning_effort: String?
            let response_format: ResponseFormat?
            let max_tokens: Int?
        }

        let body = Body(model: options.model,
                        messages: messages.map { Body.Message(role: $0.role.rawValue, content: $0.content) },
                        stream: false,
                        thinking: Body.Thinking(type: options.thinking == .off ? "disabled" : "enabled"),
                        reasoning_effort: options.thinking.effort,
                        response_format: options.jsonObject ? Body.ResponseFormat(type: "json_object") : nil,
                        max_tokens: options.maxTokens)

        let reply: Envelope = try await transport.post("chat/completions", body: body, fetch: false)
        guard let choice = reply.choices.first, let content = choice.message.content else {
            throw DeepSeekError.decoding("choices 是空的")
        }
        let usage = reply.usage.map {
            ChatUsage(promptTokens: $0.prompt_tokens ?? 0,
                      completionTokens: $0.completion_tokens ?? 0,
                      cachedPromptTokens: $0.prompt_cache_hit_tokens ?? 0)
        } ?? .zero
        return ChatReply(content: content,
                         reasoning: choice.message.reasoning_content,
                         usage: usage,
                         model: reply.model)
    }

    private struct Envelope: Decodable {
        struct Choice: Decodable {
            struct Message: Decodable {
                let content: String?
                let reasoning_content: String?
            }
            let message: Message
        }
        struct Usage: Decodable {
            let prompt_tokens: Int?
            let completion_tokens: Int?
            let prompt_cache_hit_tokens: Int?
        }
        let choices: [Choice]
        let usage: Usage?
        let model: String?
    }
}

/// 价目表（2026-12-14 核，美元 / 百万 token，§4.1）。低峰半价，这里按**标准价**算，
/// 所以显示出来的是"上限读数"，不会让用户以为比实际花得多。
public enum DeepSeekPricing {
    public struct Rates: Sendable {
        public var inputPerMillion: Double
        public var cachedInputPerMillion: Double
        public var outputPerMillion: Double
    }

    public static func rates(for model: String) -> Rates {
        switch model {
        case DeepSeekClient.Model.pro.rawValue:
            return Rates(inputPerMillion: 1.32, cachedInputPerMillion: 0.044, outputPerMillion: 3.96)
        default:
            return Rates(inputPerMillion: 0.30, cachedInputPerMillion: 0.006, outputPerMillion: 1.20)
        }
    }

    /// 美元。**命中缓存的 token 按命中价算**，剩下的按未命中价。
    public static func costUSD(model: String, usage: ChatUsage) -> Double {
        let rates = rates(for: model)
        let cached = min(usage.cachedPromptTokens, usage.promptTokens)
        let fresh = max(0, usage.promptTokens - cached)
        return (Double(fresh) * rates.inputPerMillion
            + Double(cached) * rates.cachedInputPerMillion
            + Double(usage.completionTokens) * rates.outputPerMillion) / 1_000_000
    }

    /// 显示用人民币（汇率按 7.2，只是个数量级）
    public static func costYuan(model: String, usage: ChatUsage) -> Double {
        costUSD(model: model, usage: usage) * 7.2
    }
}
