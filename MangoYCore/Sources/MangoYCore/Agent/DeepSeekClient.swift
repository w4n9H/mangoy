import Foundation

/// DeepSeek 的最小客户端：P2.1 只做**模型清单**（"测试连接"用），
/// 生成流水线（§4.2）到 P2.5 才加 —— 现在就把 chat 请求写出来只会是没验收过的代码。
public struct DeepSeekClient {
    /// 走查口子（**仅 DEBUG**）：`MANGOY_API_BASE` 指到本地假服务，才能真的看到 402/429/断网
    /// 这三种"要欠费账户或要拔网线"的失败。Release 构建里这行不存在。
    public static let baseURL: URL = {
        #if DEBUG
        if let raw = ProcessInfo.processInfo.environment["MANGOY_API_BASE"],
           let url = URL(string: raw) {
            return url
        }
        #endif
        return URL(string: "https://api.deepseek.com")!
    }()

    /// 官方 model id（`deepseek-v4-flash` 是已退役旧名，虽然仍受理，别写它）
    public enum Model: String, CaseIterable, Sendable {
        case flash = "deepseek-flash"
        case pro = "deepseek-v4-pro"

        public var displayName: String {
            switch self {
            case .flash: return "DeepSeek V4.1 Flash"
            case .pro: return "DeepSeek V4 Pro"
            }
        }
    }

    private let key: String
    private let http: HTTPClient
    private let baseURL: URL

    public init(key: String, http: HTTPClient = URLSessionHTTPClient(), baseURL: URL = DeepSeekClient.baseURL) {
        self.key = key
        self.http = http
        self.baseURL = baseURL
    }

    /// GET /models → 可用 model id。200 才算通；非 200 抛 `DeepSeekError`，文案在 `message`。
    public func listModels() async throws -> [String] {
        var request = URLRequest(url: baseURL.appendingPathComponent("models"))
        request.httpMethod = "GET"
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        let data: Data
        let response: HTTPURLResponse
        do {
            (data, response) = try await http.send(request)
        } catch let error as DeepSeekError {
            throw error
        } catch {
            throw DeepSeekError.network(error.localizedDescription)
        }

        guard response.statusCode == 200 else {
            throw DeepSeekError.from(status: response.statusCode)
        }
        struct Envelope: Decodable {
            struct Item: Decodable { let id: String }
            let data: [Item]
        }
        do {
            return try JSONDecoder().decode(Envelope.self, from: data).data.map(\.id)
        } catch {
            throw DeepSeekError.decoding(String(data: data.prefix(200), encoding: .utf8) ?? "")
        }
    }
}

public enum DeepSeekError: Error, Equatable, LocalizedError {
    case unauthorized
    case insufficientBalance
    case rateLimited
    case blocked
    case badRequest
    case server(Int)
    case network(String)
    case decoding(String)
    /// `/v1/tools/fetch` 读不出正文（403 策略拒 / 404 页面没了）。与"key 错""被挡"分开，
    /// 因为这条的正确动作是**换链接**，不是换 key 或充值。
    case fetchUnavailable(Int)

    public static func from(status: Int) -> DeepSeekError {
        switch status {
        case 400: return .badRequest
        case 401, 403: return status == 401 ? .unauthorized : .blocked
        case 402: return .insufficientBalance
        case 429: return .rateLimited
        default: return .server(status)
        }
    }

    /// Fetch 的 403/404 不谈"key/策略"—— 是那一页读不出来，换一页就行（P2 §4.3 分流表）。
    public static func from(status: Int, fetch: Bool) -> DeepSeekError {
        guard fetch else { return from(status: status) }
        switch status {
        case 403, 404: return .fetchUnavailable(status)
        default: return from(status: status)
        }
    }

    /// 首句说事、第二句说下一步（P2 §6.1 的文案表）。**别把 HTTP 码当文案给人看**。
    public var message: String {
        switch self {
        case .unauthorized:
            return "Key 不对（401）。检查有没有复制完整，或去 DeepSeek 后台重新生成一个。"
        case .insufficientBalance:
            return "DeepSeek 账户没余额了（402）。充值后再点一次 —— 重试多少次都是同一个结果。"
        case .rateLimited:
            return "DeepSeek 那边忙（429）。已经自动重试过，等半分钟再点一次。"
        case .blocked:
            return "请求被拒（403）。这个 URL 或这次请求被 DeepSeek 的安全策略挡了。"
        case .badRequest:
            return "请求参数不对（400）。这不是网络问题，重试没用。"
        case .server(let code):
            return "DeepSeek 服务出错（\(code)）。已经自动重试过，稍后再点一次。"
        case .network(let why):
            return "网络不通：\(why)。检查代理/公司网再试。"
        case .decoding(let snippet):
            let head = snippet.isEmpty ? "" : "：\(snippet)"
            return "DeepSeek 返回了读不懂的内容\(head)。"
        case .fetchUnavailable(let code):
            return "这个链接读不出正文（\(code)）。换一个链接，或者直接说想要什么。"
        }
    }

    /// 界面（`AgentSession`）只认 `errorDescription`；缺了这层，右栏会打出 `fetchUnavailable(404)`
    public var errorDescription: String? { message }
}
