import Foundation

/// RAG 解析用的严格 JSON 值：区分 int / double / bool，避免 `NSNumber` 桥接把 `1` 当 `true`。
enum RAGJSONValue: Decodable, Equatable {
    case bool(Bool)
    case int(Int)
    case double(Double)
    case string(String)
    case array([RAGJSONValue])
    case object([String: RAGJSONValue])
    case null

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() { self = .null; return }
        if let value = try? container.decode(Bool.self) { self = .bool(value); return }
        if let value = try? container.decode(Int.self) { self = .int(value); return }
        if let value = try? container.decode(Double.self) { self = .double(value); return }
        if let value = try? container.decode(String.self) { self = .string(value); return }
        if let value = try? container.decode([RAGJSONValue].self) { self = .array(value); return }
        if let value = try? container.decode([String: RAGJSONValue].self) { self = .object(value); return }
        throw DecodingError.dataCorruptedError(in: container, debugDescription: "无法解析的 JSON 值")
    }
}

enum RAGJSON {
    static func stripFences(_ content: String) -> String {
        var text = content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.hasPrefix("```") else { return text }
        if let firstNewline = text.firstIndex(of: "\n") {
            text = String(text[text.index(after: firstNewline)...])
        }
        if let fence = text.range(of: "```", options: .backwards) {
            text = String(text[..<fence.lowerBound])
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 从模型回复里取 JSON 对象：允许 ```json 围栏，允许对象外有少量说明文字（取第一个 `{` 到最后一个 `}`）。
    static func parseObject(_ content: String) -> [String: RAGJSONValue]? {
        let text = stripFences(content)
        if let data = text.data(using: .utf8),
           let value = try? JSONDecoder().decode(RAGJSONValue.self, from: data),
           case .object(let object) = value {
            return object
        }
        guard let start = text.firstIndex(of: "{"), let end = text.lastIndex(of: "}"), start <= end else {
            return nil
        }
        let sliced = String(text[start...end])
        guard let data = sliced.data(using: .utf8),
              let value = try? JSONDecoder().decode(RAGJSONValue.self, from: data),
              case .object(let object) = value else {
            return nil
        }
        return object
    }

    static func string(_ value: RAGJSONValue?) -> String? {
        if case .string(let s)? = value { return s }
        return nil
    }

    static func int(_ value: RAGJSONValue?) -> Int? {
        if case .int(let i)? = value { return i }
        if case .double(let d)? = value, d.isFinite, d.rounded() == d, d >= Double(Int.min), d <= Double(Int.max) {
            return Int(d)
        }
        return nil
    }
}

/// 解析失败原因（Result 的 Failure 必须满足 Error，故包一层；字符串字面量直接可写）。
struct RAGParseError: Error, Equatable, ExpressibleByStringLiteral, CustomStringConvertible {
    let message: String

    init(stringLiteral value: String) {
        self.message = value
    }

    init(_ message: String) {
        self.message = message
    }

    var description: String { message }
}

extension RAGError {
    static func map(_ error: Error) -> RAGError {
        if error is CancellationError { return .cancelled }
        if let urlError = error as? URLError, urlError.code == .cancelled { return .cancelled }
        if let rag = error as? RAGError { return rag }
        if let ds = error as? DeepSeekError {
            return .modelFailed(ds.errorDescription ?? String(describing: ds))
        }
        let message = (error as? LocalizedError)?.errorDescription ?? String(describing: error)
        return .modelFailed(message)
    }
}
