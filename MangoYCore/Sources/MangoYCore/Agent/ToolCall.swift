import Foundation

/// loop 里的一个工具调用（P2a §4）。**入口宽松、校验严格**：
/// 模型偶尔带 ```json 围栏或前后说一句话，剥掉就行；但字段名/类型一个都不能含糊。
public enum LoopTool: String, Hashable, Sendable, CaseIterable {
    case canvas
    /// 当前画布还没有块时，一次性写出一整张新画布（结构同 `CanvasDraft`）。
    case createCanvas = "create_canvas"
    case read
    case ls
    case grep
    case search
    case fetch
    case ask
    /// 结束。提示词教的是 `{"tool":"done","summary":"…"}`；`{"tool":"canvas","type":"done"}` 也认。
    case done
}

public struct ToolCall: Hashable, Sendable {
    public var tool: LoopTool
    /// 去掉 `tool` 键之后的原样字段（值保持 `JSONValue`，类型错误由校验层报 `wrong_type`）
    public var fields: [String: JSONValue]

    public init(tool: LoopTool, fields: [String: JSONValue]) {
        self.tool = tool
        self.fields = fields
    }

    public subscript(key: String) -> JSONValue? { fields[key] }
}

// MARK: - 轻量 JSON 值

public enum JSONValue: Hashable, Sendable {
    case string(String)
    case int(Int)
    case double(Double)
    case bool(Bool)
    case null
    case array([JSONValue])
    case object([String: JSONValue])

    public var stringValue: String? { if case .string(let v) = self { return v }; return nil }
    public var intValue: Int? { if case .int(let v) = self { return v }; return nil }
    public var doubleValue: Double? {
        switch self {
        case .double(let v): return v
        case .int(let v): return Double(v)
        default: return nil
        }
    }
    public var boolValue: Bool? { if case .bool(let v) = self { return v }; return nil }
    public var arrayValue: [JSONValue]? { if case .array(let v) = self { return v }; return nil }
    public var objectValue: [String: JSONValue]? { if case .object(let v) = self { return v }; return nil }
    public var isNull: Bool { if case .null = self { return true }; return false }

    public static func from(_ any: Any) -> JSONValue? {
        if any is NSNull { return .null }
        if let text = any as? String { return .string(text) }
        if let number = any as? NSNumber {
            // ⚠️ 不能 `is Bool`：NSNumber 桥接会把 0/1 认成布尔（P2.3 踩过）
            if CFGetTypeID(number) == CFBooleanGetTypeID() { return .bool(number.boolValue) }
            let value = number.doubleValue
            if value.rounded() == value, abs(value) < 1e15 { return .int(Int(value)) }
            return .double(value)
        }
        if let list = any as? [Any] {
            let mapped = list.compactMap { from($0) }
            return mapped.count == list.count ? .array(mapped) : nil
        }
        if let object = any as? [String: Any] {
            var out: [String: JSONValue] = [:]
            for (key, value) in object {
                guard let converted = from(value) else { return nil }
                out[key] = converted
            }
            return .object(out)
        }
        return nil
    }
}

// MARK: - JSONValue 编解码（tools 的 parameters 用 JSONValue 声明）

extension JSONValue: Codable {
    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() { self = .null; return }
        if let value = try? container.decode(Bool.self) { self = .bool(value); return }
        if let value = try? container.decode(Int.self) { self = .int(value); return }
        if let value = try? container.decode(Double.self) { self = .double(value); return }
        if let value = try? container.decode(String.self) { self = .string(value); return }
        if let value = try? container.decode([JSONValue].self) { self = .array(value); return }
        if let value = try? container.decode([String: JSONValue].self) { self = .object(value); return }
        throw DecodingError.dataCorruptedError(in: container, debugDescription: "无法解析 JSONValue")
    }

    public func encode(to encoder: Encoder) throws {
        switch self {
        case .string(let value):
            var c = encoder.singleValueContainer(); try c.encode(value)
        case .int(let value):
            var c = encoder.singleValueContainer(); try c.encode(value)
        case .double(let value):
            var c = encoder.singleValueContainer(); try c.encode(value)
        case .bool(let value):
            var c = encoder.singleValueContainer(); try c.encode(value)
        case .null:
            var c = encoder.singleValueContainer(); try c.encodeNil()
        case .array(let list):
            var c = encoder.unkeyedContainer()
            for item in list { try c.encode(item) }
        case .object(let dict):
            var c = encoder.container(keyedBy: DynamicCodingKey.self)
            for key in dict.keys.sorted() {
                try c.encode(dict[key], forKey: DynamicCodingKey(stringValue: key)!)
            }
        }
    }
}

private struct DynamicCodingKey: CodingKey {
    var stringValue: String
    var intValue: Int?
    init?(stringValue: String) { self.stringValue = stringValue; self.intValue = nil }
    init?(intValue: Int) { self.stringValue = String(intValue); self.intValue = intValue }
}

// MARK: - 错误

/// 回喂给模型的错误码。**前 8 个是 §6 定的语义码**，其余是格式/访问闸的码。
public enum ToolErrorCode: String, Hashable, Sendable {
    // §6 固定 8 种
    case unknownBlock = "unknown_block"
    case invalidEnum = "invalid_enum"
    case textTooLong = "text_too_long"
    case relationDuplicate = "relation_duplicate"
    case relationSelf = "relation_self"
    case outsideCanvas = "outside_canvas"
    case budgetExceeded = "budget_exceeded"
    // create_canvas / canvas
    case canvasInvalid = "canvas_invalid"
    case canvasExists = "canvas_exists"
    case noCanvas = "no_canvas"
    // 格式（模型改了就能过）
    case notJSON = "not_json"
    case unknownTool = "unknown_tool"
    case unknownType = "unknown_type"
    case unknownField = "unknown_field"
    case missingField = "missing_field"
    case wrongType = "wrong_type"
    case relationMissing = "relation_missing"
    // 访问闸（§4 / §9 第 8 条）
    case outsideRoot = "outside_root"
    case sensitivePath = "sensitive_path"
    case notText = "not_text"
    case tooLarge = "too_large"
    case notFound = "not_found"
}

/// 一次 op 被拒的原因：`code` 给模型看（它按 code 改），`message` 给人和模型读，`hint` 是下一步。
public struct ToolFailure: Error, Hashable, Sendable, LocalizedError {
    public var code: ToolErrorCode
    public var message: String
    public var hint: String?

    public init(code: ToolErrorCode, message: String, hint: String? = nil) {
        self.code = code
        self.message = message
        self.hint = hint
    }

    public var errorDescription: String? { message }
}

// MARK: - 解析

public enum ToolCallParser {

    /// 把原生 `tool_call` 的 `function.name` + `function.arguments` 解成本地 `ToolCall`。
    /// 工具名与参数 schema 由请求的 `tools` 字段下发（见 `AgentToolSchemas`），这里只做解码与枚举校验。
    public static func parse(name: String, arguments: String) throws -> ToolCall {
        guard let tool = LoopTool(rawValue: name) else {
            let allowed = LoopTool.allCases.map(\.rawValue).joined(separator: " / ")
            throw ToolFailure(code: .unknownTool, message: "工具 `\(name)` 不认识", hint: "只能用 \(allowed)")
        }
        let trimmed = arguments.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return ToolCall(tool: tool, fields: [:]) }
        guard let data = trimmed.data(using: .utf8),
              let any = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) else {
            throw ToolFailure(code: .notJSON, message: "`arguments` 不是合法 JSON",
                              hint: "参数必须是 JSON 对象（形状见请求里的 tools schema）")
        }
        guard let object = any as? [String: Any] else {
            throw ToolFailure(code: .notJSON, message: "`arguments` 顶层必须是对象 `{...}`", hint: nil)
        }
        var fields: [String: JSONValue] = [:]
        for (key, value) in object {
            guard let converted = JSONValue.from(value) else {
                throw ToolFailure(code: .wrongType, message: "字段 `\(key)` 的值类型不支持", hint: nil)
            }
            fields[key] = converted
        }
        return ToolCall(tool: tool, fields: fields)
    }

    /// 把 op 的 `fields` 渲染回一行 JSON（回喂给模型用）。
    public static func renderJSON(_ object: [String: JSONValue]) -> String {
        var segments: [String] = []
        for key in object.keys.sorted() {
            guard let value = object[key] else { continue }
            segments.append("\"\(escaped(key))\":\(render(value))")
        }
        return "{" + segments.joined(separator: ",") + "}"
    }

    static func render(_ value: JSONValue) -> String {
        switch value {
        case .string(let text): return "\"\(escaped(text))\""
        case .int(let number): return String(number)
        case .double(let number): return String(number)
        case .bool(let flag): return flag ? "true" : "false"
        case .null: return "null"
        case .array(let list): return "[" + list.map(render).joined(separator: ",") + "]"
        case .object(let dict): return renderJSON(dict)
        }
    }

    private static func escaped(_ text: String) -> String {
        text.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\n", with: "\\n")
            .replacingOccurrences(of: "\r", with: "\\r")
            .replacingOccurrences(of: "\t", with: "\\t")
    }
}
