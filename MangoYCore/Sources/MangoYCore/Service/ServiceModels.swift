import Foundation
import Security

/// P5.2 §4.2：一次性访问口令。只存内存，不写文件 / UserDefaults / 日志 / 错误 / 调用记录。
public struct ServiceToken: Hashable, Sendable {
    public let value: String
    public let issuedAt: Date

    public init(value: String, issuedAt: Date = Date()) {
        self.value = value
        self.issuedAt = issuedAt
    }

    /// 32 字节随机数 → base64url（43 字符，无 `=` 填充）。
    public static func generate(now: Date = Date()) -> ServiceToken {
        var bytes = [UInt8](repeating: 0, count: 32)
        let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        if status != errSecSuccess {
            var rng = SystemRandomNumberGenerator()
            for index in bytes.indices {
                bytes[index] = UInt8.random(in: 0...255, using: &rng)
            }
        }
        let encoded = Data(bytes)
            .base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        return ServiceToken(value: encoded, issuedAt: now)
    }

    /// 常量时间比较：先比长度再按位异或累加，不提前返回。
    public func matches(_ candidate: String) -> Bool {
        Self.constantTimeEquals(value, candidate)
    }

    public func matches(_ other: ServiceToken) -> Bool {
        Self.constantTimeEquals(value, other.value)
    }

    public static func constantTimeEquals(_ lhs: String, _ rhs: String) -> Bool {
        let a = Array(lhs.utf8)
        let b = Array(rhs.utf8)
        let count = max(a.count, b.count)
        var diff = a.count ^ b.count
        for index in 0..<count {
            let x = index < a.count ? Int(a[index]) : 0
            let y = index < b.count ? Int(b[index]) : 0
            diff |= (x ^ y)
        }
        return diff == 0
    }
}

/// P5.2 §4.2：最薄的 HTTP 请求形状（`LoopbackServer` 收完字节后组装；单测直接构造）。
public struct HTTPRequest: Sendable, Equatable {
    public var method: String
    public var path: String
    public var headers: [String: String]
    public var body: Data

    public init(method: String, path: String, headers: [String: String] = [:], body: Data = Data()) {
        self.method = method
        self.path = path
        self.headers = headers
        self.body = body
    }

    /// 头名大小写不敏感查找。
    public func header(_ name: String) -> String? {
        let target = name.lowercased()
        return headers.first { $0.key.lowercased() == target }?.value
    }

    /// `Authorization: Bearer <token>` 里的 token；非 Bearer / 为空 → nil。
    public var bearerToken: String? {
        guard let auth = header("Authorization") else { return nil }
        let trimmed = auth.trimmingCharacters(in: .whitespacesAndNewlines)
        let prefix = "bearer "
        guard trimmed.count > prefix.count,
              trimmed.prefix(prefix.count).lowercased() == prefix else { return nil }
        let token = trimmed.dropFirst(prefix.count).trimmingCharacters(in: .whitespacesAndNewlines)
        return token.isEmpty ? nil : token
    }
}

/// P5.2 §4.2：HTTP 响应。JSON 响应固定带 `Content-Type` / `Cache-Control: no-store` / `X-Content-Type-Options`，不下发 CORS 头。
public struct HTTPResponse: Sendable, Equatable {
    public var status: Int
    public var headers: [String: String]
    public var body: Data

    public init(status: Int, headers: [String: String] = [:], body: Data = Data()) {
        self.status = status
        self.headers = headers
        self.body = body
    }

    public static func json(status: Int, object: Any, extraHeaders: [String: String] = [:]) -> HTTPResponse {
        let data = (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]))
            ?? Data("{}".utf8)
        var headers = extraHeaders
        headers["Content-Type"] = "application/json; charset=utf-8"
        headers["Cache-Control"] = "no-store"
        headers["X-Content-Type-Options"] = "nosniff"
        return HTTPResponse(status: status, headers: headers, body: data)
    }

    public static func error(status: Int, code: String, message: String,
                             headers: [String: String] = [:]) -> HTTPResponse {
        json(status: status, object: ["error": ["code": code, "message": message]], extraHeaders: headers)
    }

    public var jsonObject: [String: Any]? {
        (try? JSONSerialization.jsonObject(with: body, options: [])) as? [String: Any]
    }

    public var bodyText: String {
        String(data: body, encoding: .utf8) ?? ""
    }
}

/// P5.2 §4.4：一条外部调用记录（`~/.mangoy/service/calls.jsonl`，append-only）。
/// **绝不记录** token / Authorization 头 / 完整请求头 / 模型原文 / 证据全文。
public struct ServiceCall: Codable, Hashable, Sendable, Identifiable {
    public enum Kind: String, Codable, Sendable {
        case search, ask, health, other
    }

    public enum Outcome: String, Codable, Sendable {
        case ok, refused, denied, failed
    }

    public let id: UUID
    public let at: Date
    public let client: String
    public let kind: Kind
    public let query: String?
    public let scope: String
    public let outcome: Outcome
    public let detail: String?
    public let durationMS: Int

    public init(
        id: UUID = UUID(),
        at: Date,
        client: String,
        kind: Kind,
        query: String?,
        scope: String,
        outcome: Outcome,
        detail: String?,
        durationMS: Int
    ) {
        self.id = id
        self.at = at
        self.client = client
        self.kind = kind
        self.query = query
        self.scope = scope
        self.outcome = outcome
        self.detail = detail
        self.durationMS = durationMS
    }

    /// 来源应用解析（纯函数）：`X-MangoY-Client` 优先（截 60）；否则 `User-Agent` 首个
    /// `product/version` 的 product；否则「未知应用」。
    public static func client(from headers: [String: String]) -> String {
        func headerValue(_ name: String) -> String? {
            let target = name.lowercased()
            return headers.first { $0.key.lowercased() == target }?.value
        }
        if let explicit = headerValue("X-MangoY-Client")?
            .trimmingCharacters(in: .whitespacesAndNewlines), !explicit.isEmpty {
            return String(explicit.prefix(60))
        }
        if let agent = headerValue("User-Agent")?
            .trimmingCharacters(in: .whitespacesAndNewlines), !agent.isEmpty {
            let first = agent.split(separator: " ", omittingEmptySubsequences: true).first.map(String.init) ?? ""
            let product = first.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false)
                .first.map(String.init) ?? ""
            let cleaned = product.trimmingCharacters(in: .whitespacesAndNewlines)
            if !cleaned.isEmpty { return String(cleaned.prefix(60)) }
        }
        return "未知应用"
    }

    /// query 只记前 200 字；空白 / 空 → nil。
    public static func truncatedQuery(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return String(trimmed.prefix(200))
    }
}
