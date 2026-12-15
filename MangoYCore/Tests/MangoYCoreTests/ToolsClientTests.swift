import XCTest
@testable import MangoYCore

// P2.2 的验收（docs/P2-functional-design.md §8）：408/429/5xx 重试后成功；402/403/404 不重试；
// 内网地址各类各一条拒绝；URL > 8192 拒绝；截断按行/按字节。**门禁永不联网**，全部走假传输。

// MARK: - 假传输

private final class ScriptedHTTP: HTTPClient {
    struct Reply {
        var status: Int
        var body: String
        var failure: Error?

        init(status: Int = 200, body: String = "{}", failure: Error? = nil) {
            self.status = status
            self.body = body
            self.failure = failure
        }
    }

    private var replies: [Reply]
    private(set) var calls = 0
    private(set) var requests: [URLRequest] = []

    init(_ replies: [Reply]) {
        self.replies = replies.isEmpty ? [Reply()] : replies
    }

    static func ok(_ body: String = "{}") -> ScriptedHTTP { ScriptedHTTP([Reply(body: body)]) }

    /// 同一个状态码一直重复（"一直 500"不用自己铺满 5 次）。
    static func status(_ code: Int, _ body: String = "{}") -> ScriptedHTTP {
        ScriptedHTTP([Reply(status: code, body: body)])
    }

    /// 状态码序列：跑完最后一个就一直重复它。
    static func series(_ statuses: [Int], body: String = "{}") -> ScriptedHTTP {
        ScriptedHTTP(statuses.map { Reply(status: $0, body: body) })
    }

    static func failing(_ error: Error) -> ScriptedHTTP { ScriptedHTTP([Reply(failure: error)]) }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        calls += 1
        requests.append(request)
        let reply = replies.count > 1 ? replies.removeFirst() : replies[0]
        if let failure = reply.failure { throw failure }
        let response = HTTPURLResponse(url: request.url ?? URL(string: "https://api.deepseek.com")!,
                                       statusCode: reply.status,
                                       httpVersion: "HTTP/1.1",
                                       headerFields: nil)!
        return (Data(reply.body.utf8), response)
    }

    /// 最后一次请求的 JSON body（断言 count / need_content / url 这类参数用）。
    func sentJSON() -> [String: Any] {
        guard let body = requests.last?.httpBody,
              let object = try? JSONSerialization.jsonObject(with: body) as? [String: Any] else { return [:] }
        return object
    }
}

/// 记录退避时长，不真等 —— 5 次尝试全走真退避要 7 秒，门禁不能这么烧。
private final class SleepSpy: @unchecked Sendable {
    private(set) var intervals: [TimeInterval] = []

    func immediatePolicy(maxAttempts: Int = 5) -> RetryPolicy {
        RetryPolicy(maxAttempts: maxAttempts,
                    sleep: { [weak self] interval in self?.intervals.append(interval) })
    }
}

private let apiBase = URL(string: "https://api.deepseek.com")!

// MARK: - UrlGuard

final class UrlGuardTests: XCTestCase {

    func testAcceptsPublicURL() throws {
        let url = try UrlGuard.validate("  https://example.com/a?b=1#c  ")
        XCTAssertEqual(url.scheme, "https")
        XCTAssertEqual(url.host, "example.com")
        XCTAssertEqual(url.absoluteString, "https://example.com/a?b=1#c", "首尾空白要被 trim")
        XCTAssertEqual(try UrlGuard.validate("http://example.com").scheme, "http")
    }

    /// §4.3 的八类 + 三条域名后缀各来一条：都是"本地直接拒"，不是等 DeepSeek 报错。
    func testRejectsInternalHosts() {
        let hosts = [
            "localhost", "127.0.0.1", "0.0.0.0", "::1",
            "10.1.2.3", "192.168.1.1", "172.20.0.1", "172.16.0.1", "172.31.255.254",
            "169.254.1.1", "100.64.0.1", "100.127.255.254",
            "nas.local", "svc.internal", "box.lan",
        ]
        for host in hosts {
            let raw = host.contains(":") ? "http://[\(host)]/x" : "http://\(host)/x"
            do {
                _ = try UrlGuard.validate(raw)
                XCTFail("\(host) 应该被拒")
            } catch let error as UrlGuardError {
                guard case .internalHost = error else {
                    XCTFail("\(host) 抛的是 \(error)，不是 internalHost")
                    continue
                }
                XCTAssertTrue(error.message.contains("内网地址不外发"), "\(host) 的文案没说清为什么拒")
            } catch {
                XCTFail("\(host) 抛了非 UrlGuardError：\(error)")
            }
        }
    }

    /// P6.2 审查补测：非规范写法不能绕过"内网地址不外发"——
    /// 简写 IPv4、十进制/十六进制/八进制整数、IPv4 映射 IPv6、链路本地 IPv6 都要拒。
    func testRejectsNonCanonicalInternalForms() {
        let raws = [
            "http://127.1/",
            "http://2130706433/",
            "http://0x7f.0.0.1/",
            "http://0177.0.0.1/",
            "http://[::ffff:127.0.0.1]/",
            "http://[::ffff:7f00:1]/",
            "http://[::]/",
            "http://[fe80::1]/",
        ]
        for raw in raws {
            XCTAssertThrowsError(try UrlGuard.validate(raw), raw) { error in
                guard case UrlGuardError.internalHost = error else {
                    return XCTFail("\(raw) 应判 internalHost，实际 \(error)")
                }
            }
        }
        // 公网 IPv6 不要误伤
        for raw in ["https://[2606:4700:4700::1111]/", "https://[2001:4860:4860::8888]/"] {
            XCTAssertNoThrow(try UrlGuard.validate(raw), raw)
        }
    }

    /// 边界值：172.15/172.32 是公网段，别一起拒了（多拒一条 = 用户粘个正常链接也报错）。
    func testPublicAddressesNearTheBoundariesAreAccepted() {
        for host in ["172.15.0.1", "172.32.0.1", "8.8.8.8", "1.1.1.1", "192.169.0.1", "100.63.0.1"] {
            XCTAssertNoThrow(try UrlGuard.validate("https://\(host)/"), "\(host) 是公网地址")
            XCTAssertFalse(UrlGuard.looksInternal(host), host)
        }
    }

    func testRejectsTooLongURL() {
        let raw = "https://example.com/" + String(repeating: "a", count: 8200)
        XCTAssertGreaterThan(raw.count, UrlGuard.maxURLChars)
        XCTAssertThrowsError(try UrlGuard.validate(raw)) { error in
            guard case .tooLong(let count) = error as? UrlGuardError else {
                return XCTFail("错误类型是 \(error)")
            }
            XCTAssertEqual(count, raw.count)
            XCTAssertTrue((error as? UrlGuardError)?.message.contains("8192") ?? false)
        }
    }

    func testAcceptsURLExactlyAtTheLimit() {
        let head = "https://example.com/"
        let raw = head + String(repeating: "a", count: UrlGuard.maxURLChars - head.count)
        XCTAssertEqual(raw.count, UrlGuard.maxURLChars)
        XCTAssertNoThrow(try UrlGuard.validate(raw))
    }

    func testRejectsCredentials() {
        // 账密会跟着请求头落到日志里，而 DeepSeek 抓页也不需要它
        for raw in ["https://user:pass@example.com/x", "https://user@example.com/x"] {
            XCTAssertThrowsError(try UrlGuard.validate(raw)) { error in
                XCTAssertEqual(error as? UrlGuardError, .credentials, raw)
            }
        }
    }

    func testRejectsOtherScheme() {
        XCTAssertThrowsError(try UrlGuard.validate("ftp://example.com/x")) { error in
            XCTAssertEqual(error as? UrlGuardError, .scheme("ftp"))
        }
        XCTAssertThrowsError(try UrlGuard.validate("file:///etc/passwd")) { error in
            XCTAssertEqual(error as? UrlGuardError, .scheme("file"))
        }
    }

    func testRejectsEmptyAndRelative() {
        XCTAssertThrowsError(try UrlGuard.validate("   \n ")) { error in
            XCTAssertEqual(error as? UrlGuardError, .empty)
        }
        XCTAssertThrowsError(try UrlGuard.validate("/path/only")) { error in
            XCTAssertEqual(error as? UrlGuardError, .notAbsolute)
        }
        XCTAssertThrowsError(try UrlGuard.validate("example.com/x")) { error in
            XCTAssertEqual(error as? UrlGuardError, .notAbsolute, "少了 scheme 就不算完整网址")
        }
    }

    func testEveryErrorHasHumanMessage() {
        let errors: [UrlGuardError] = [
            .empty, .tooLong(9000), .notAbsolute, .scheme("ftp"),
            .noHost, .credentials, .internalHost("10.0.0.1"),
        ]
        for error in errors {
            XCTAssertGreaterThan(error.message.count, 12, "\(error) 的文案太短，只剩提示语")
            XCTAssertFalse(error.message.contains("UrlGuardError"), "文案不该出现类型名")
        }
    }

    /// 右栏把错误交给 `LocalizedError.errorDescription`，不认 `.message`。
    /// 不桥接的话界面上写的是 `fetchUnavailable(404)`（2026-12-14 真机撞见）。
    func testErrorsBridgeToLocalizedError() {
        let urlErrors: [UrlGuardError] = [.empty, .noHost, .internalHost("10.0.0.1")]
        for error in urlErrors {
            let description = (error as? LocalizedError)?.errorDescription
            XCTAssertEqual(description, error.message, "\(error) 没桥到 errorDescription")
        }

        let apiErrors: [DeepSeekError] = [
            .unauthorized, .insufficientBalance, .rateLimited, .blocked,
            .badRequest, .server(500), .network("超时"), .fetchUnavailable(404),
        ]
        for error in apiErrors {
            let description = (error as? LocalizedError)?.errorDescription
            XCTAssertEqual(description, error.message, "\(error) 没桥到 errorDescription")
            XCTAssertFalse(description?.contains("DeepSeekError") ?? true, "文案不该出现类型名")
        }
    }
}

// MARK: - 截断

final class TextBudgetTests: XCTestCase {

    func testKeepsShortText() {
        let text = "第一行\n第二行"
        let result = TextBudget.truncate(text)
        XCTAssertEqual(result.text, text)
        XCTAssertEqual(result.omittedLines, 0)
    }

    func testTruncatesByLineCount() {
        let lines = (0..<2500).map { "L\($0)" }
        let result = TextBudget.truncate(lines.joined(separator: "\n"))
        XCTAssertEqual(result.omittedLines, 500)
        XCTAssertEqual(result.text.split(separator: "\n", omittingEmptySubsequences: false).count, 2000)
        XCTAssertTrue(result.text.hasPrefix("L0\n"))
        XCTAssertTrue(result.text.hasSuffix("L1999"), "保留的是前 2000 行")
    }

    func testTruncatesByByteBudget() {
        let lines = (0..<200).map { _ in String(repeating: "x", count: 999) }
        let result = TextBudget.truncate(lines.joined(separator: "\n"))
        XCTAssertLessThanOrEqual(result.text.utf8.count, ToolLimits.maxBytes)
        XCTAssertGreaterThan(result.omittedLines, 0)
        XCTAssertLessThanOrEqual(result.text.split(separator: "\n").count, ToolLimits.maxLines)
    }

    /// 单行 120KB（压缩过的 HTML）：不能算成"0 行"返回空串，否则读者以为这页没内容。
    func testSingleOversizedLineIsCutByBytesNotDropped() {
        let line = String(repeating: "汉", count: 40_000) // 120KB
        let result = TextBudget.truncate(line)
        XCTAssertEqual(result.omittedLines, 1)
        XCTAssertFalse(result.text.isEmpty)
        XCTAssertLessThanOrEqual(result.text.utf8.count, ToolLimits.maxBytes)
        XCTAssertTrue(result.text.allSatisfy { $0 == "汉" }, "不能把多字节字符劈一半")
    }

    func testPreviewAppendsEllipsis() {
        let long = String(repeating: "a", count: 9000)
        let preview = TextBudget.preview(long)
        XCTAssertEqual(preview.count, ToolLimits.maxBodyChars + 1)
        XCTAssertTrue(preview.hasSuffix("…"))
        XCTAssertEqual(TextBudget.preview("短的"), "短的")
    }
}

// MARK: - 重试

final class RetryPolicyTests: XCTestCase {

    func testRetryableStatusWhitelist() {
        for status in [408, 429, 500, 502, 503, 504] {
            XCTAssertTrue(RetryPolicy.isRetryable(status), "\(status) 应该可重试")
        }
        for status in [400, 401, 402, 403, 404, 200] {
            XCTAssertFalse(RetryPolicy.isRetryable(status), "\(status) 不该重试")
        }
    }

    func testDelayIsClampedToTheLastStep() {
        let policy = RetryPolicy.standard
        XCTAssertEqual(policy.maxAttempts, 5)
        XCTAssertEqual(policy.attemptTimeout, 20)
        XCTAssertEqual((1...5).map { policy.delay(forAttempt: $0) }, [1, 2, 4, 4, 4])
    }
}

// MARK: - Search

final class SearchClientTests: XCTestCase {

    private func searchClient(_ http: ScriptedHTTP, policy: RetryPolicy = .immediate()) -> SearchClient {
        SearchClient(key: "sk-test", http: http, baseURL: apiBase, policy: policy)
    }

    func testParsesHitsAndDropsItemsWithoutURL() async throws {
        let http = ScriptedHTTP.ok("""
            {"results":[
              {"title":"A","url":"https://a.example/1","summary":"摘要A",
               "rerank_score":1.8,"authority":4,"site_name":"A站","date":"2026-12-01"},
              {"title":"没网址","url":"","summary":"该丢"},
              {"title":"只有 url","url":"https://c.example/2"},
              {"url":"https://d.example/3","snippet":"从 snippet 兜底"}
            ]}
            """)
        let hits = try await searchClient(http).search("swift 并发")
        XCTAssertEqual(hits.count, 3, "没有 url 的条目要丢掉")
        XCTAssertEqual(hits[0].title, "A")
        XCTAssertEqual(hits[0].summary, "摘要A")
        XCTAssertEqual(hits[0].score, 1.8)
        XCTAssertEqual(hits[0].authority, 4)
        XCTAssertEqual(hits[0].siteName, "A站")
        XCTAssertEqual(hits[0].date, "2026-12-01")
        XCTAssertNil(hits[0].body, "needContent=false 时没有正文")
        XCTAssertEqual(hits[1].summary, "", "title/summary 缺字段要退成空串，不能崩")
        XCTAssertEqual(hits[2].summary, "从 snippet 兜底")
    }

    func testRequestShape() async throws {
        let http = ScriptedHTTP.ok(#"{"results":[]}"#)
        _ = try await searchClient(http).search("一句话输入")
        let request = try XCTUnwrap(http.requests.first)
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.url?.path, "/v1/tools/search")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer sk-test")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/json")
        XCTAssertEqual(request.timeoutInterval, 20, "单次尝试 20s（重试在客户端外侧）")

        let json = http.sentJSON()
        XCTAssertEqual(json["query"] as? String, "一句话输入")
        XCTAssertEqual(json["count"] as? Int, 6, "默认取 6 条")
        XCTAssertEqual(json["need_content"] as? Bool, false)
    }

    func testCountIsClampedToOfficialRange() async throws {
        let low = ScriptedHTTP.ok(#"{"results":[]}"#)
        _ = try await searchClient(low).search("q", count: 0)
        XCTAssertEqual(low.sentJSON()["count"] as? Int, 1, "官方下限 1")

        let high = ScriptedHTTP.ok(#"{"results":[]}"#)
        _ = try await searchClient(high).search("q", count: 100)
        XCTAssertEqual(high.sentJSON()["count"] as? Int, 50, "官方上限 50")
    }

    func testContentIsPreviewedTo8000Characters() async throws {
        let body = String(repeating: "文", count: 9000)
        let http = ScriptedHTTP.ok(#"{"results":[{"title":"t","url":"https://a.example","content":"\#(body)"}]}"#)
        let hits = try await searchClient(http).search("q", needContent: true)
        let content = try XCTUnwrap(hits.first?.body)
        XCTAssertEqual(content.count, ToolLimits.maxBodyChars + 1)
        XCTAssertTrue(content.hasSuffix("…"))
        XCTAssertTrue(http.sentJSON()["need_content"] as? Bool ?? false)
    }

    func testEmptyResultsIsNotAnError() async throws {
        let hits = try await searchClient(ScriptedHTTP.ok("{}")).search("q")
        XCTAssertTrue(hits.isEmpty, "没有 results 字段 = 没搜到，不是失败")
    }

    func testRetryableStatusesThenSuccess() async throws {
        for code in [408, 429, 500, 502, 503, 504] {
            let http = ScriptedHTTP.series([code, code, 200], body: #"{"results":[]}"#)
            _ = try await searchClient(http).search("q")
            XCTAssertEqual(http.calls, 3, "\(code) 应该重试到成功")
        }
    }

    func testNonRetryableStatusesFailImmediately() async {
        let cases: [(Int, DeepSeekError)] = [
            (400, .badRequest), (401, .unauthorized),
            (402, .insufficientBalance), (403, .blocked), (404, .server(404)),
        ]
        for (code, expected) in cases {
            let http = ScriptedHTTP.status(code)
            do {
                _ = try await searchClient(http).search("q")
                XCTFail("HTTP \(code) 应该抛错")
            } catch let error as DeepSeekError {
                XCTAssertEqual(error, expected, "HTTP \(code)")
                XCTAssertFalse(error.message.isEmpty)
            } catch {
                XCTFail("HTTP \(code) 抛了非 DeepSeekError：\(error)")
            }
            XCTAssertEqual(http.calls, 1, "HTTP \(code) 不该重试")
        }
    }

    func testGivesUpAfterFiveAttempts() async {
        let http = ScriptedHTTP.status(500)
        do {
            _ = try await searchClient(http).search("q")
            XCTFail("应该抛错")
        } catch let error as DeepSeekError {
            XCTAssertEqual(error, .server(500))
        } catch {
            XCTFail("抛了非 DeepSeekError：\(error)")
        }
        XCTAssertEqual(http.calls, 5, "最多 5 次")
    }

    func testBackoffSequenceIsOneTwoFour() async throws {
        let sleepSpy = SleepSpy()
        let http = ScriptedHTTP.series([503, 503, 503, 503, 200], body: #"{"results":[]}"#)
        _ = try await searchClient(http, policy: sleepSpy.immediatePolicy()).search("q")
        XCTAssertEqual(http.calls, 5)
        XCTAssertEqual(sleepSpy.intervals, [1, 2, 4, 4], "§4.3：1s / 2s / 4s，之后按 4s 重复")
    }

    func testNetworkFailureIsRetriedThenWrapped() async {
        let sleepSpy = SleepSpy()
        let http = ScriptedHTTP.failing(URLError(.notConnectedToInternet))
        do {
            _ = try await searchClient(http, policy: sleepSpy.immediatePolicy()).search("q")
            XCTFail("应该抛错")
        } catch let error as DeepSeekError {
            guard case .network(let why) = error else { return XCTFail("错误类型是 \(error)") }
            XCTAssertFalse(why.isEmpty)
        } catch {
            XCTFail("抛了非 DeepSeekError：\(error)")
        }
        XCTAssertEqual(http.calls, 5, "断网也走满 5 次（可能是瞬时抖动）")
        XCTAssertEqual(sleepSpy.intervals, [1, 2, 4, 4])
    }

    func testGarbageBodyIsDecodingErrorAndNotRetried() async {
        let http = ScriptedHTTP.ok("<html>gateway</html>")
        do {
            _ = try await searchClient(http).search("q")
            XCTFail("应该抛 decoding")
        } catch let error as DeepSeekError {
            guard case .decoding = error else { return XCTFail("错误类型是 \(error)") }
        } catch {
            XCTFail("抛了非 DeepSeekError：\(error)")
        }
        XCTAssertEqual(http.calls, 1, "解不动是格式问题，重试没用")
    }
}

// MARK: - Fetch

final class FetchClientTests: XCTestCase {

    private func fetchClient(_ http: ScriptedHTTP, policy: RetryPolicy = .immediate()) -> FetchClient {
        FetchClient(key: "sk-test", http: http, baseURL: apiBase, policy: policy)
    }

    func testParsesPageAndSendsPOST() async throws {
        let http = ScriptedHTTP.ok(##"{"title":"标题","content":"# 正文\n\n第二行"}"##)
        let page = try await fetchClient(http).fetch("https://example.com/a")
        XCTAssertEqual(page.title, "标题")
        XCTAssertEqual(page.markdown, "# 正文\n\n第二行")
        XCTAssertEqual(page.omittedLines, 0)
        XCTAssertEqual(page.url.absoluteString, "https://example.com/a")

        let request = try XCTUnwrap(http.requests.first)
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.url?.path, "/v1/tools/fetch")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer sk-test")
        XCTAssertEqual(http.sentJSON()["url"] as? String, "https://example.com/a")
    }

    /// 内网地址必须**在本地就拒**、一次网络都不发 —— 这是 §4.3 唯一"重后果"的那条。
    func testInternalURLIsRejectedBeforeAnyRequest() async {
        let http = ScriptedHTTP.ok()
        do {
            _ = try await fetchClient(http).fetch("http://10.251.72.10:9030/query")
            XCTFail("内网地址应该被拒")
        } catch let error as UrlGuardError {
            XCTAssertTrue(error.message.contains("内网地址不外发"))
        } catch {
            XCTFail("抛了非 UrlGuardError：\(error)")
        }
        XCTAssertEqual(http.calls, 0, "本地预检失败时不该发请求")
    }

    func testOversizedURLIsRejectedBeforeAnyRequest() async {
        let http = ScriptedHTTP.ok()
        let raw = "https://example.com/" + String(repeating: "a", count: 9000)
        do {
            _ = try await fetchClient(http).fetch(raw)
            XCTFail("超长 URL 应该被拒")
        } catch let error as UrlGuardError {
            guard case .tooLong = error else { return XCTFail("错误类型是 \(error)") }
        } catch {
            XCTFail("抛了非 UrlGuardError：\(error)")
        }
        XCTAssertEqual(http.calls, 0)
    }

    func testUnreadablePageIsFetchUnavailableAndNotRetried() async {
        for code in [403, 404] {
            let http = ScriptedHTTP.status(code)
            do {
                _ = try await fetchClient(http).fetch("https://example.com/gone")
                XCTFail("HTTP \(code) 应该抛错")
            } catch let error as DeepSeekError {
                XCTAssertEqual(error, .fetchUnavailable(code))
                XCTAssertTrue(error.message.contains("读不出正文"), "文案该让人换链接，不是换 key")
            } catch {
                XCTFail("抛了非 DeepSeekError：\(error)")
            }
            XCTAssertEqual(http.calls, 1, "§4.3：403/404 不重试")
        }
    }

    func testBadRequestAndAuthErrorsAreNotRetried() async {
        let cases: [(Int, DeepSeekError)] = [
            (400, .badRequest), (401, .unauthorized), (402, .insufficientBalance),
        ]
        for (code, expected) in cases {
            let http = ScriptedHTTP.status(code)
            do {
                _ = try await fetchClient(http).fetch("https://example.com/x")
                XCTFail("HTTP \(code) 应该抛错")
            } catch let error as DeepSeekError {
                XCTAssertEqual(error, expected, "HTTP \(code)")
            } catch {
                XCTFail("抛了非 DeepSeekError：\(error)")
            }
            XCTAssertEqual(http.calls, 1, "HTTP \(code) 不该重试")
        }
    }

    func testRetriesServerErrorThenSucceeds() async throws {
        let http = ScriptedHTTP.series([500, 200], body: #"{"title":"t","content":"ok"}"#)
        let page = try await fetchClient(http).fetch("https://example.com/x")
        XCTAssertEqual(page.markdown, "ok")
        XCTAssertEqual(http.calls, 2)
    }

    func testLongPageIsTruncatedAndReportsOmittedLines() async throws {
        let content = (0..<2500).map { "行\($0)" }.joined(separator: "\n")
        // 真换行不能直接塞进 JSON 字符串字面量，得转成 \n
        let escaped = content.replacingOccurrences(of: "\n", with: "\\n")
        let http = ScriptedHTTP.ok(#"{"title":"长页","content":"\#(escaped)"}"#)
        let page = try await fetchClient(http).fetch("https://example.com/long")
        XCTAssertEqual(page.omittedLines, 500, "落盘时要写明少了几行，别让人以为看到全文")
        XCTAssertEqual(page.markdown.split(separator: "\n", omittingEmptySubsequences: false).count, 2000)
        XCTAssertLessThanOrEqual(page.markdown.utf8.count, ToolLimits.maxBytes)
    }

    func testMissingContentBecomesEmptyPage() async throws {
        let page = try await fetchClient(ScriptedHTTP.ok(#"{"title":"只有标题"}"#)).fetch("https://example.com/x")
        XCTAssertEqual(page.markdown, "")
        XCTAssertEqual(page.omittedLines, 0)
    }
}

// MARK: - 失败文案（P2.6 §6.1）

final class FailurePathTests: XCTestCase {

    private let apiBase = URL(string: "https://api.deepseek.com")!

    private func fetchClient(_ http: ScriptedHTTP, policy: RetryPolicy = .immediate()) -> FetchClient {
        FetchClient(key: "sk-test", http: http, baseURL: apiBase, policy: policy)
    }

    /// 取消不能伪装成「网络不通」：`Task.cancel()` 下 URLSession 抛的是 `URLError(.cancelled)`，
    /// 落进宽 `catch` 就会变成一条失败文案，用户点了「停止」却看到红字（§5.4）。
    func testCancelledRequestIsNotReportedAsNetworkFailure() async {
        let http = ScriptedHTTP.failing(URLError(.cancelled))
        let spy = SleepSpy()
        do {
            _ = try await fetchClient(http, policy: spy.immediatePolicy()).fetch("https://example.com/x")
            XCTFail("取消应该抛 CancellationError")
        } catch is CancellationError {
            // 正确
        } catch {
            XCTFail("取消被说成了「\(error)」—— 界面会显示成失败")
        }
        XCTAssertEqual(http.calls, 1, "取消之后不该再重试")
        XCTAssertTrue(spy.intervals.isEmpty, "取消之后不该退避等待")
    }

    func testNetworkErrorsAreExplainedInChinese() {
        let cases: [(URLError.Code, String)] = [
            (.notConnectedToInternet, "没连上网"),
            (.timedOut, "超时"),
            (.cannotConnectToHost, "连不上"),
            (.networkConnectionLost, "断"),
            (.secureConnectionFailed, "TLS"),
        ]
        for (code, expected) in cases {
            let text = NetworkReason.describe(URLError(code))
            XCTAssertTrue(text.contains(expected), "\(code) 的说法是「\(text)」，没提 \(expected)")
        }
        // 说不清的错误也得有话说，不能空着
        XCTAssertFalse(NetworkReason.describe(NSError(domain: "x", code: 1)).isEmpty)
    }

    /// §6.1：429/5xx 要让用户知道**已经自动重试过**，不然会以为点一次就扔了。
    func testExhaustedRetriesSayTheyAlreadyRetried() async {
        let http = ScriptedHTTP.status(429)
        let spy = SleepSpy()
        do {
            _ = try await fetchClient(http, policy: spy.immediatePolicy()).fetch("https://example.com/x")
            XCTFail("429 五次之后应该抛")
        } catch let error as DeepSeekError {
            XCTAssertEqual(error, .rateLimited)
            XCTAssertTrue(error.message.contains("重试"), "文案没提重试：\(error.message)")
        } catch {
            XCTFail("抛了非 DeepSeekError：\(error)")
        }
        XCTAssertEqual(http.calls, 5, "标准策略试 5 次")
        XCTAssertEqual(spy.intervals.count, 4, "5 次尝试只睡 4 次（最后一次不睡）")
    }
}
