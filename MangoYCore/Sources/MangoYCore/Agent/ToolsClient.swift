import Foundation

/// 检索/读取那一步的两个客户端（P2 §4.3）：`POST /v1/tools/search`、`POST /v1/tools/fetch`。
///
/// 用独立 API 而不是模型内建 `deepseek_web_search`：内建工具的正文在加密字段里**落不了盘**
/// （P1 §5.3 要求块 > 16k 时全文落盘），且失败只能读成 `unavailable`，归不了因。
///
/// 参数与重试全部照抄 MangoX 真机跑过的那套（`mangox/Agent/PiRpcTransport.swift:2025–2034`）：
/// 单次 20s、最多 5 次、退避 1s/2s/4s、可重试 408/429/5xx。

public struct RetryPolicy: Sendable {
    public var maxAttempts: Int
    public var backoff: [TimeInterval]
    public var attemptTimeout: TimeInterval
    /// 测试注入用；生产走默认的真 `Task.sleep`。
    public var sleep: @Sendable (TimeInterval) async throws -> Void

    public init(maxAttempts: Int = 5,
                backoff: [TimeInterval] = [1, 2, 4],
                attemptTimeout: TimeInterval = 20,
                sleep: @escaping @Sendable (TimeInterval) async throws -> Void = { try await Task.sleep(for: .seconds($0)) }) {
        self.maxAttempts = maxAttempts
        self.backoff = backoff
        self.attemptTimeout = attemptTimeout
        self.sleep = sleep
    }

    public static let standard = RetryPolicy()

    /// 测试用：退避不真等，调用次数照样记录。
    public static func immediate() -> RetryPolicy { RetryPolicy(sleep: { _ in }) }

    func delay(forAttempt attempt: Int) -> TimeInterval {
        guard !backoff.isEmpty else { return 0 }
        return backoff[min(max(attempt - 1, 0), backoff.count - 1)]
    }

    /// 402 重试多少次都是同一个结果；408/429/5xx 才是"等一会再来"。
    static func isRetryable(_ status: Int) -> Bool {
        [408, 429, 500, 502, 503, 504].contains(status)
    }
}

/// 一次输出的硬上限（P2 §4.3）。截断按**行**边界算、预算按 UTF-8 字节 —— 多字节字符不会被劈一半。
public enum ToolLimits {
    public static let maxLines = 2000
    public static let maxBytes = 80_000
    public static let maxBodyChars = 8_000
}

public enum TextBudget {
    /// 返回 `(截断后的正文, 丢掉的行数)`。**单行超长（压缩过的 HTML）按整行算 1**，
    /// 否则"80KB 一行"会被算成 0 行保留、返回空串 —— 读者会以为这页本来就没内容。
    public static func truncate(_ text: String) -> (text: String, omittedLines: Int) {
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        var bytes = 0
        var kept = 0
        for line in lines {
            bytes += line.utf8.count + 1
            if kept >= ToolLimits.maxLines || bytes > ToolLimits.maxBytes { break }
            kept += 1
        }
        if kept == 0, lines.count == 1 {
            return (bytePrefix(lines[0], limit: ToolLimits.maxBytes), 1)
        }
        guard kept < lines.count else { return (text, 0) }
        return (lines[0..<kept].joined(separator: "\n"), lines.count - kept)
    }

    /// 按 UTF-8 字节取前缀，且**不劈开多字节字符**（往回退到完整字形边界）。
    static func bytePrefix(_ text: Substring, limit: Int) -> String {
        var used = 0
        var out = ""
        for character in text {
            let width = character.utf8.count
            if used + width > limit { break }
            used += width
            out.append(character)
        }
        return out
    }

    public static func preview(_ text: String, limit: Int = ToolLimits.maxBodyChars) -> String {
        guard text.count > limit else { return text }
        return String(text.prefix(limit)) + "…"
    }
}

public struct SearchHit: Hashable, Sendable {
    public var title: String
    public var url: String
    public var summary: String
    /// `rerank_score`：相关/权威/新鲜度合成，≥1.5 算好结果（选页规则用得到）。
    public var score: Double?
    /// 0–4，≥3 是高权威站点。
    public var authority: Int?
    public var siteName: String?
    public var date: String?
    /// 只有 `needContent: true` 时才有，已按 8000 字符截过。
    public var body: String?

    public init(title: String, url: String, summary: String,
                score: Double? = nil, authority: Int? = nil,
                siteName: String? = nil, date: String? = nil, body: String? = nil) {
        self.title = title
        self.url = url
        self.summary = summary
        self.score = score
        self.authority = authority
        self.siteName = siteName
        self.date = date
        self.body = body
    }
}

public struct FetchedPage: Hashable, Sendable {
    public var url: URL
    public var title: String
    public var markdown: String
    /// 被截掉的行数（0 = 完整）。落盘原文时要把这个数写进说明，别让读者以为看到了全文。
    public var omittedLines: Int

    public init(url: URL, title: String, markdown: String, omittedLines: Int) {
        self.url = url
        self.title = title
        self.markdown = markdown
        self.omittedLines = omittedLines
    }
}

// MARK: - 共享传输

struct ToolsTransport {
    let key: String
    let http: HTTPClient
    let baseURL: URL
    let policy: RetryPolicy

    /// 注意这里的控制流：`http.send` 的失败**必须自己接住**，不能用一个宽 catch 兜整个循环 ——
    /// 那样"当场抛"的错误会被同一个 catch 捞回来接着重试（已踩：402 也被重试满 5 次）。
    /// 退避只在"还要再试一次"时睡，最后一次失败后不睡（否则放弃前白等 4 秒）。
    func post<Body: Encodable, Reply: Decodable>(_ path: String,
                                                 body: Body,
                                                 fetch: Bool) async throws -> Reply {
        var request = URLRequest(url: baseURL.appendingPathComponent(path))
        request.httpMethod = "POST"
        request.timeoutInterval = policy.attemptTimeout
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(body)

        var lastFailure = DeepSeekError.network("一次请求都没发出去")
        let attempts = max(policy.maxAttempts, 1)

        for attempt in 1...attempts {
            let data: Data
            let response: HTTPURLResponse
            do {
                (data, response) = try await http.send(request)
            } catch let error as DeepSeekError {
                lastFailure = error
                if attempt == attempts { break }
                try await policy.sleep(policy.delay(forAttempt: attempt))
                continue
            } catch {
                // 取消要原样往上抛：URLSession 给的是 `URLError(.cancelled)`，
                // 漏进下面那行就成了「网络不通」，用户点了停止却看到红字
                if NetworkReason.isCancellation(error) { throw CancellationError() }
                lastFailure = .network(NetworkReason.describe(error))
                if attempt == attempts { break }
                try await policy.sleep(policy.delay(forAttempt: attempt))
                continue
            }

            if response.statusCode == 200 {
                do {
                    return try JSONDecoder().decode(Reply.self, from: data)
                } catch {
                    // 解不动是格式变了：重试拿到的是同一份坏数据
                    throw DeepSeekError.decoding(String(data: data.prefix(200), encoding: .utf8) ?? "")
                }
            }

            let mapped = DeepSeekError.from(status: response.statusCode, fetch: fetch)
            // 不可重试的码当场抛：402 重试只会让人多等 7 秒拿到同一个答案
            guard RetryPolicy.isRetryable(response.statusCode), attempt < attempts else {
                throw mapped
            }
            lastFailure = mapped
            try await policy.sleep(policy.delay(forAttempt: attempt))
        }
        throw lastFailure
    }
}

// MARK: - 搜索

public struct SearchClient {
    private let transport: ToolsTransport

    public init(key: String,
                http: HTTPClient = URLSessionHTTPClient(),
                baseURL: URL = DeepSeekClient.baseURL,
                policy: RetryPolicy = .standard) {
        transport = ToolsTransport(key: key, http: http, baseURL: baseURL, policy: policy)
    }

    /// 默认取 6 条（上限 50，我们不需要那么多 —— 选页只取前 3 页 Fetch）。
    public func search(_ query: String, count: Int = 6, needContent: Bool = false) async throws -> [SearchHit] {
        struct Body: Encodable {
            let query: String
            let count: Int
            let need_content: Bool
        }
        let reply: Envelope = try await transport.post("v1/tools/search",
                                                       body: Body(query: query,
                                                                  count: min(max(count, 1), 50),
                                                                  need_content: needContent),
                                                       fetch: false)
        return (reply.results ?? []).compactMap { item in
            guard let url = item.url, !url.isEmpty else { return nil }
            return SearchHit(title: item.title ?? "",
                             url: url,
                             summary: item.summary ?? item.snippet ?? "",
                             score: item.rerank_score,
                             authority: item.authority,
                             siteName: item.site_name,
                             date: item.date,
                             body: item.content.map { TextBudget.preview($0) })
        }
    }

    private struct Envelope: Decodable {
        struct Item: Decodable {
            let title: String?
            let url: String?
            let summary: String?
            let snippet: String?
            let content: String?
            let rerank_score: Double?
            let authority: Int?
            let site_name: String?
            let date: String?
        }
        let results: [Item]?
    }
}

// MARK: - 读取

public struct FetchClient {
    private let transport: ToolsTransport

    public init(key: String,
                http: HTTPClient = URLSessionHTTPClient(),
                baseURL: URL = DeepSeekClient.baseURL,
                policy: RetryPolicy = .standard) {
        transport = ToolsTransport(key: key, http: http, baseURL: baseURL, policy: policy)
    }

    /// `url` 先过 `UrlGuard`（内网/超长/带账密一律本地拒），再发请求。
    public func fetch(_ rawURL: String) async throws -> FetchedPage {
        let url = try UrlGuard.validate(rawURL)
        struct Body: Encodable { let url: String }
        let reply: Reply = try await transport.post("v1/tools/fetch", body: Body(url: url.absoluteString), fetch: true)
        let content = reply.content ?? ""
        let trimmed = TextBudget.truncate(content)
        return FetchedPage(url: url,
                           title: reply.title ?? "",
                           markdown: trimmed.text,
                           omittedLines: trimmed.omittedLines)
    }

    private struct Reply: Decodable {
        let title: String?
        let content: String?
    }
}
