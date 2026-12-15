import Foundation

/// loop 里的一个工具调用（P2a §4）。**入口宽松、校验严格**：
/// 模型偶尔带 ```json 围栏或前后说一句话，剥掉就行；但字段名/类型一个都不能含糊。
public enum LoopTool: String, Hashable, Sendable, CaseIterable {
    case canvas
    case read
    case ls
    case grep
    case search
    case fetch
    case ask
    /// 结束。提示词教的是 `{"tool":"done","summary":"…"}`；`{"tool":"canvas","type":"done"}` 也认。
    case done

    /// 只读画布、不写：`get` 单独计入 get 预算
    var isCanvas: Bool { self == .canvas }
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

// MARK: - 错误

/// 回喂给模型的错误码。**前 8 个是 §6 定的语义码**，其余是格式/访问闸的码。
public enum ToolErrorCode: String, Hashable, Sendable {
    // §6 固定 8 种
    case unknownBlock = "unknown_block"
    case invalidEnum = "invalid_enum"
    case textTooLong = "text_too_long"
    case bodyTooLong = "body_too_long"
    case relationDuplicate = "relation_duplicate"
    case relationSelf = "relation_self"
    case outsideCanvas = "outside_canvas"
    case budgetExceeded = "budget_exceeded"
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

    /// 从模型这一步的输出里解出一个 `ToolCall`。剥 ```json 围栏、前后多余的话。
    public static func parse(_ raw: String) throws -> ToolCall {
        let body = firstJSONObject(in: raw)
        guard !body.isEmpty else {
            throw ToolFailure(code: .notJSON, message: "这一步的输出里没有 JSON 对象",
                              hint: "只输出一个 JSON 对象，形如 {\"tool\":\"canvas\",\"type\":\"get\",\"block\":\"b1\"}")
        }
        guard let data = body.data(using: .utf8),
              let any = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) else {
            throw ToolFailure(code: .notJSON, message: "不是合法 JSON",
                              hint: "只输出一个 JSON 对象，不要解释、不要围栏")
        }
        guard let object = any as? [String: Any] else {
            throw ToolFailure(code: .notJSON, message: "顶层必须是对象 `{...}`", hint: nil)
        }
        guard let rawTool = object["tool"] as? String else {
            throw ToolFailure(code: .missingField, message: "缺 `tool`", hint: "写 \"tool\":\"canvas|read|ls|grep|search|fetch|ask|done\"")
        }
        guard let tool = LoopTool(rawValue: rawTool) else {
            let allowed = LoopTool.allCases.map(\.rawValue).joined(separator: " / ")
            throw ToolFailure(code: .unknownTool, message: "`tool` 的取值 `\(rawTool)` 不认识",
                              hint: "只能用 \(allowed)")
        }
        var fields: [String: JSONValue] = [:]
        for (key, value) in object where key != "tool" {
            guard let converted = JSONValue.from(value) else {
                throw ToolFailure(code: .wrongType, message: "字段 `\(key)` 的值类型不支持", hint: nil)
            }
            fields[key] = converted
        }
        return ToolCall(tool: tool, fields: fields)
    }

    /// 取 `}` 到 `{` 的最大区间（容忍前后的话与围栏）。
    static func firstJSONObject(in raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let start = trimmed.firstIndex(of: "{"),
              let end = trimmed.lastIndex(of: "}"),
              start < end else { return "" }
        return String(trimmed[start...end])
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
