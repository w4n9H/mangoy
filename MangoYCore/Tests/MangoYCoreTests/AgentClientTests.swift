import XCTest
@testable import MangoYCore

/// P2.1 的三条验收：① 200 能解出 model id ② 状态码映射成能读的中文 ③ 不重试（重试是 P2.2 的事）。
final class AgentClientTests: XCTestCase {

    private final class FakeHTTP: HTTPClient {
        var calls = 0
        var status = 200
        var body: Data
        var failure: Error?

        init(status: Int = 200, body: String, failure: Error? = nil) {
            self.status = status
            self.body = Data(body.utf8)
            self.failure = failure
        }

        func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
            calls += 1
            if let failure { throw failure }
            let response = HTTPURLResponse(
                url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: nil
            )!
            return (body, response)
        }
    }

    private func client(_ http: FakeHTTP) -> DeepSeekClient {
        DeepSeekClient(key: "sk-test", http: http)
    }

    func testListModelsParsesIdsAndIgnoresUnknownFields() async throws {
        let http = FakeHTTP(body: """
            {"object":"list","data":[
              {"id":"deepseek-flash","object":"model","owned_by":"deepseek","created":1760000000},
              {"id":"deepseek-v4-pro","object":"model","owned_by":"deepseek"}
            ]}
            """)
        let ids = try await client(http).listModels()
        XCTAssertEqual(ids, ["deepseek-flash", "deepseek-v4-pro"])
        XCTAssertEqual(http.calls, 1)
    }

    func testStatusMapsToTypedError() async {
        let cases: [(Int, DeepSeekError)] = [
            (400, .badRequest), (401, .unauthorized), (402, .insufficientBalance),
            (403, .blocked), (429, .rateLimited), (500, .server(500)), (503, .server(503)),
        ]
        for (status, expected) in cases {
            let http = FakeHTTP(status: status, body: #"{"error":{"message":"x"}}"#)
            do {
                _ = try await client(http).listModels()
                XCTFail("HTTP \(status) 应该抛错")
            } catch let error as DeepSeekError {
                XCTAssertEqual(error, expected, "HTTP \(status)")
                XCTAssertFalse(error.message.isEmpty)
                // 文案里不许只剩数字：给出"下一步"是 P2 §6.1 的硬要求
                XCTAssertGreaterThan(error.message.count, 12, "HTTP \(status) 的文案太短")
            } catch {
                XCTFail("HTTP \(status) 抛了非 DeepSeekError：\(error)")
            }
            // 客户端**不做重试**：一次失败一次调用（重试在 P2.2 的 Search/Fetch 层，按状态码白名单）
            XCTAssertEqual(http.calls, 1, "HTTP \(status) 被重试了")
        }
    }

    func testNetworkFailureIsWrappedNotLeaked() async {
        let http = FakeHTTP(body: "", failure: URLError(.notConnectedToInternet))
        do {
            _ = try await client(http).listModels()
            XCTFail("应该抛 network")
        } catch let error as DeepSeekError {
            guard case .network(let why) = error else { return XCTFail("错误类型是 \(error)") }
            XCTAssertFalse(why.isEmpty)
            XCTAssertTrue(error.message.hasPrefix("网络不通"))
        } catch {
            XCTFail("抛了非 DeepSeekError：\(error)")
        }
    }

    func testGarbageBodyIsDecodingError() async {
        let http = FakeHTTP(body: "<html>gateway</html>")
        do {
            _ = try await client(http).listModels()
            XCTFail("应该抛 decoding")
        } catch let error as DeepSeekError {
            guard case .decoding = error else { return XCTFail("错误类型是 \(error)") }
        } catch {
            XCTFail("抛了非 DeepSeekError：\(error)")
        }
    }

    func testModelsMatchDocumentedIds() {
        // 官方价目表 2026-12-14：deepseek-flash / deepseek-v4-pro；旧名 deepseek-v4-flash 已退役，不许出现在代码里
        XCTAssertEqual(DeepSeekClient.Model.flash.rawValue, "deepseek-flash")
        XCTAssertEqual(DeepSeekClient.Model.pro.rawValue, "deepseek-v4-pro")
        XCTAssertFalse(DeepSeekClient.Model.allCases.map(\.rawValue).contains("deepseek-v4-flash"))
    }
}
