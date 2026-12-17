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

/// 模型返回的一次原生工具调用（官方 API 的 `tool_calls[]`）。
public struct ChatToolCall: Hashable, Sendable {
    public var id: String
    public var name: String
    /// 原样的 JSON 字符串参数（形状由请求的 `tools` schema 定）
    public var arguments: String

    public init(id: String, name: String, arguments: String) {
        self.id = id
        self.name = name
        self.arguments = arguments
    }
}

/// 请求里下发的工具定义（官方 API `tools[]` → `function`）：名字、说明、参数 JSON Schema。
public struct ToolSchema: Hashable, Sendable {
    public var name: String
    public var description: String
    /// JSON Schema 对象（`{"type":"object","properties":{…},"required":[…],"additionalProperties":false}`）
    public var parameters: [String: JSONValue]

    public init(name: String, description: String, parameters: [String: JSONValue]) {
        self.name = name
        self.description = description
        self.parameters = parameters
    }
}

public struct ChatMessage: Hashable, Sendable {
    public enum Role: String, Sendable {
        case system
        case user
        case assistant
        /// 工具执行结果回喂（`role: "tool"`，配 `toolCallID`）
        case tool
    }

    public var role: Role
    public var content: String
    /// `role == .tool`：回的是哪个 tool_call
    public var toolCallID: String?
    /// `role == .assistant`：这一轮模型要调的工具（原样回传进下一条请求）
    public var toolCalls: [ChatToolCall]
    /// `role == .assistant`：thinking 模式返回的 `reasoning_content`（工具回环里随消息带回）
    public var reasoning: String?

    public init(role: Role, content: String) {
        self.role = role
        self.content = content
        self.toolCallID = nil
        self.toolCalls = []
        self.reasoning = nil
    }

    /// 工具结果消息：`role: "tool"` + 对应 `tool_call_id`。
    public init(toolCallID: String, content: String) {
        self.role = .tool
        self.content = content
        self.toolCallID = toolCallID
        self.toolCalls = []
        self.reasoning = nil
    }

    /// 模型这一轮的 assistant 消息（带 tool_calls，content 通常为空）。
    public init(toolCalls: [ChatToolCall], content: String = "", reasoning: String? = nil) {
        self.role = .assistant
        self.content = content
        self.toolCallID = nil
        self.toolCalls = toolCalls
        self.reasoning = reasoning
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
    /// 原生工具调用（可能为空；为空时 content 是最终回答）
    public var toolCalls: [ChatToolCall] = []
}

/// `POST /chat/completions`（OpenAI 兼容形状，§4.1）。
public struct ChatClient {
    public struct Options: Sendable {
        public var model: String
        public var thinking: ThinkingLevel
        /// 要 JSON 的调用才开 `response_format: json_object`（RAG 等无工具场景）
        public var jsonObject: Bool
        public var maxTokens: Int?
        /// 原生工具定义：随请求 `tools` 字段下发（agent loop 必传）
        public var tools: [ToolSchema]

        public init(model: String = DeepSeekClient.Model.flash.rawValue,
                    thinking: ThinkingLevel = .high,
                    jsonObject: Bool = false,
                    maxTokens: Int? = nil,
                    tools: [ToolSchema] = []) {
            self.model = model
            self.thinking = thinking
            self.jsonObject = jsonObject
            self.maxTokens = maxTokens
            self.tools = tools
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
            struct ToolCallPayload: Encodable {
                struct Function: Encodable {
                    let name: String
                    let arguments: String
                }
                let id: String
                let type: String
                let function: Function
            }
            struct Tool: Encodable {
                struct Function: Encodable {
                    let name: String
                    let description: String
                    let parameters: [String: JSONValue]
                }
                let type: String
                let function: Function
            }
            struct Message: Encodable {
                let role: String
                let content: String
                let tool_call_id: String?
                let tool_calls: [ToolCallPayload]?
                let reasoning_content: String?
            }

            let model: String
            let messages: [Message]
            let stream: Bool
            let thinking: Thinking
            let reasoning_effort: String?
            let response_format: ResponseFormat?
            let max_tokens: Int?
            let tools: [Tool]?
        }

        let body = Body(
            model: options.model,
            messages: messages.map { message in
                Body.Message(
                    role: message.role.rawValue,
                    content: message.content,
                    tool_call_id: message.toolCallID,
                    tool_calls: message.toolCalls.isEmpty ? nil : message.toolCalls.map {
                        Body.ToolCallPayload(id: $0.id, type: "function",
                                             function: .init(name: $0.name, arguments: $0.arguments))
                    },
                    reasoning_content: message.role == .assistant ? message.reasoning : nil)
            },
            stream: false,
            thinking: Body.Thinking(type: options.thinking == .off ? "disabled" : "enabled"),
            reasoning_effort: options.thinking.effort,
            response_format: options.jsonObject ? Body.ResponseFormat(type: "json_object") : nil,
            max_tokens: options.maxTokens,
            tools: options.tools.isEmpty ? nil : options.tools.map {
                Body.Tool(type: "function",
                          function: .init(name: $0.name, description: $0.description,
                                          parameters: $0.parameters))
            })

        let reply: Envelope = try await transport.post("chat/completions", body: body, fetch: false)
        guard let choice = reply.choices.first else {
            throw DeepSeekError.decoding("choices 是空的")
        }
        let content = choice.message.content ?? ""
        let toolCalls: [ChatToolCall] = (choice.message.tool_calls ?? []).compactMap { raw in
            guard let id = raw.id, let name = raw.function?.name else { return nil }
            return ChatToolCall(id: id, name: name, arguments: raw.function?.arguments ?? "{}")
        }
        guard !content.isEmpty || !toolCalls.isEmpty else {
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
                         model: reply.model,
                         toolCalls: toolCalls)
    }

    private struct Envelope: Decodable {
        struct Choice: Decodable {
            struct Message: Decodable {
                struct ToolCall: Decodable {
                    struct Function: Decodable {
                        let name: String?
                        let arguments: String?
                    }
                    let id: String?
                    let type: String?
                    let function: Function?
                }
                let content: String?
                let reasoning_content: String?
                let tool_calls: [ToolCall]?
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
