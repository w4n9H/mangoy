import Foundation

/// 只看"发出去、拿回来"。测试注入假实现，门禁**永远不联网**（P2 §9 第 3 条）。
public protocol HTTPClient: AnyObject {
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse)
}

public final class URLSessionHTTPClient: HTTPClient {
    private let session: URLSession

    public init(timeout: TimeInterval = 20) {
        let config = URLSessionConfiguration.ephemeral   // 不留 cookie/缓存：这是 API 客户端，不是浏览器
        config.timeoutIntervalForRequest = timeout        // P2 §4.3：单次尝试 20s，重试由调用方做
        config.waitsForConnectivity = false               // 断网立刻失败，别让界面等系统"等到有网"
        session = URLSession(configuration: config)
    }

    public func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw DeepSeekError.network("响应不是 HTTP")
        }
        return (data, http)
    }
}
