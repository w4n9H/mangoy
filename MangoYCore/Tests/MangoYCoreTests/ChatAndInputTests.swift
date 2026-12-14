import XCTest
@testable import MangoYCore

// MARK: - Chat 客户端

final class ChatClientTests: XCTestCase {

    private final class FakeHTTP: HTTPClient {
        var calls = 0
        var status = 200
        var body: Data
        var requests: [URLRequest] = []

        init(_ json: String, status: Int = 200) {
            body = Data(json.utf8)
            self.status = status
        }

        func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
            calls += 1
            requests.append(request)
            return (body, HTTPURLResponse(url: request.url!, statusCode: status,
                                          httpVersion: "HTTP/1.1", headerFields: nil)!)
        }

        func sentJSON() -> [String: Any] {
            guard let body = requests.last?.httpBody,
                  let object = try? JSONSerialization.jsonObject(with: body) as? [String: Any] else { return [:] }
            return object
        }
    }

    private func client(_ http: FakeHTTP) -> ChatClient {
        ChatClient(key: "sk-test", http: http,
                   baseURL: URL(string: "https://api.deepseek.com")!, policy: .immediate())
    }

    private let reply = """
    {"model":"deepseek-flash","choices":[{"message":{"role":"assistant","content":"{\\"a\\":1}","reasoning_content":"想一想"}}],
     "usage":{"prompt_tokens":1200,"completion_tokens":300,"prompt_cache_hit_tokens":800}}
    """

    func testParsesContentReasoningAndUsage() async throws {
        let http = FakeHTTP(reply)
        let result = try await client(http).complete([ChatMessage(role: .user, content: "hi")],
                                                     options: .init())
        XCTAssertEqual(result.content, #"{"a":1}"#)
        XCTAssertEqual(result.reasoning, "想一想")
        XCTAssertEqual(result.usage, ChatUsage(promptTokens: 1200, completionTokens: 300, cachedPromptTokens: 800))
        XCTAssertEqual(result.model, "deepseek-flash")
        XCTAssertEqual(http.requests.first?.url?.path, "/chat/completions")
        XCTAssertEqual(http.requests.first?.value(forHTTPHeaderField: "Authorization"), "Bearer sk-test")
    }

    /// thinking 默认是开的：要关必须显式 `disabled`（§3.1 坑 1）。
    func testThinkingOffIsExplicitInBody() async throws {
        let http = FakeHTTP(reply)
        _ = try await client(http).complete([], options: .init(thinking: .off))
        let json = http.sentJSON()
        XCTAssertEqual((json["thinking"] as? [String: Any])?["type"] as? String, "disabled")
        XCTAssertNil(json["reasoning_effort"], "关掉思考就别带 effort")
        XCTAssertEqual(json["stream"] as? Bool, false)
    }

    func testThinkingLevelsMapToEffort() async throws {
        for (level, effort) in [(ThinkingLevel.low, "low"), (.high, "high"), (.max, "max")] {
            let http = FakeHTTP(reply)
            _ = try await client(http).complete([], options: .init(thinking: level))
            let json = http.sentJSON()
            XCTAssertEqual((json["thinking"] as? [String: Any])?["type"] as? String, "enabled")
            XCTAssertEqual(json["reasoning_effort"] as? String, effort)
        }
    }

    func testJSONObjectFormatOnlyWhenAsked() async throws {
        let plain = FakeHTTP(reply)
        _ = try await client(plain).complete([], options: .init(jsonObject: false))
        XCTAssertNil(plain.sentJSON()["response_format"])

        let json = FakeHTTP(reply)
        _ = try await client(json).complete([], options: .init(jsonObject: true))
        XCTAssertEqual((json.sentJSON()["response_format"] as? [String: Any])?["type"] as? String, "json_object")
    }

    func testEmptyChoicesIsDecodingError() async {
        let http = FakeHTTP(#"{"choices":[]}"#)
        do {
            _ = try await client(http).complete([], options: .init())
            XCTFail("应该抛错")
        } catch let error as DeepSeekError {
            guard case .decoding = error else { return XCTFail("错误类型是 \(error)") }
        } catch {
            XCTFail("抛了非 DeepSeekError：\(error)")
        }
    }

    func testStatusIsMappedAndRetriedByPolicy() async {
        let http = FakeHTTP(#"{"error":{"message":"x"}}"#, status: 402)
        do {
            _ = try await client(http).complete([], options: .init())
            XCTFail("应该抛错")
        } catch let error as DeepSeekError {
            XCTAssertEqual(error, .insufficientBalance)
            XCTAssertTrue(error.message.contains("余额"))
        } catch {
            XCTFail("抛了非 DeepSeekError：\(error)")
        }
        XCTAssertEqual(http.calls, 1, "402 不重试")
    }
}

final class DeepSeekPricingTests: XCTestCase {

    func testCachedTokensUseCachedPrice() {
        let allCached = ChatUsage(promptTokens: 1_000_000, completionTokens: 0, cachedPromptTokens: 1_000_000)
        let noneCached = ChatUsage(promptTokens: 1_000_000, completionTokens: 0, cachedPromptTokens: 0)
        XCTAssertEqual(DeepSeekPricing.costUSD(model: "deepseek-flash", usage: allCached), 0.006, accuracy: 1e-9)
        XCTAssertEqual(DeepSeekPricing.costUSD(model: "deepseek-flash", usage: noneCached), 0.30, accuracy: 1e-9)
    }

    func testOutputIsPricedHigherThanInput() {
        let usage = ChatUsage(promptTokens: 0, completionTokens: 1_000_000)
        XCTAssertEqual(DeepSeekPricing.costUSD(model: "deepseek-flash", usage: usage), 1.20, accuracy: 1e-9)
        XCTAssertEqual(DeepSeekPricing.costUSD(model: "deepseek-v4-pro", usage: usage), 3.96, accuracy: 1e-9)
    }

    func testCachedNeverExceedsPrompt() {
        // 服务端偶尔给 cache_hit > prompt（不该发生）：别算成负数
        let usage = ChatUsage(promptTokens: 100, completionTokens: 0, cachedPromptTokens: 500)
        XCTAssertEqual(DeepSeekPricing.costUSD(model: "deepseek-flash", usage: usage), 0.000_000_6, accuracy: 1e-9)
    }
}

// MARK: - 输入识别

final class InputClassifierTests: XCTestCase {

    func testSingleURL() {
        XCTAssertEqual(InputClassifier.classify("https://mp.weixin.qq.com/s/abc"), .url("https://mp.weixin.qq.com/s/abc"))
        XCTAssertEqual(InputClassifier.classify("  http://example.com/a?b=1  "), .url("http://example.com/a?b=1"))
    }

    /// 带空格的 URL 会被判成主题 —— §6.1 明说"识别错时用户能立刻看懂"
    func testURLWithSpacesFallsBackToTopic() {
        XCTAssertEqual(InputClassifier.classify("https://example.com/a b"), .topic("https://example.com/a b"))
        XCTAssertEqual(InputClassifier.classify("看看 https://example.com"), .topic("看看 https://example.com"))
    }

    func testExistingDocumentPath() {
        let path = "/tmp/mangoy-classify.md"
        FileManager.default.createFile(atPath: path, contents: Data("# 标题".utf8))
        defer { try? FileManager.default.removeItem(atPath: path) }
        XCTAssertEqual(InputClassifier.classify(path), .file(URL(fileURLWithPath: path)))
    }

    func testMissingOrWrongExtensionIsNotAFile() {
        XCTAssertEqual(InputClassifier.classify("/tmp/does-not-exist.md"), .topic("/tmp/does-not-exist.md"))
        let path = "/tmp/mangoy-classify.png"
        FileManager.default.createFile(atPath: path, contents: Data([0x89]))
        defer { try? FileManager.default.removeItem(atPath: path) }
        XCTAssertEqual(InputClassifier.classify(path), .topic(path))
    }

    func testPastedMarkdownIsLongText() {
        let body = "# 标题\n\n- 第一条\n- 第二条\n" + String(repeating: "正文内容。", count: 60)
        XCTAssertEqual(InputClassifier.classify(body), .longText(body))
        XCTAssertEqual(InputClassifier.classify("冰岛人口"), .topic("冰岛人口"))
        // 短但有结构：还不够长，仍按主题处理（否则一句话带个 - 就当成文档）
        XCTAssertEqual(InputClassifier.classify("# 标题\n- 一条"), .topic("# 标题\n- 一条"))
    }

    func testLabelsMatchDocument() {
        XCTAssertEqual(AgentInput.url("https://a.com").label, "网页")
        XCTAssertEqual(AgentInput.file(URL(fileURLWithPath: "/a.md")).label, "文档")
        XCTAssertEqual(AgentInput.longText("x").label, "长文")
        XCTAssertEqual(AgentInput.topic("x").label, "主题")
    }
}

// MARK: - 选页与提示词

final class PagePickerTests: XCTestCase {

    private func hit(_ url: String, score: Double?, authority: Int?) -> SearchHit {
        SearchHit(title: url, url: url, summary: "", score: score, authority: authority)
    }

    func testFiltersByAuthorityOrScore() {
        let hits = [hit("https://a", score: 0.4, authority: 1),
                    hit("https://b", score: 2.0, authority: 1),
                    hit("https://c", score: nil, authority: 4)]
        let picked = PagePicker.pick(from: hits)
        // 过滤看"权威 ≥3 或 分数 ≥1.5"，排序只看分数降序（权威高但没分的不许插队）
        XCTAssertEqual(picked.map(\.url), ["https://b", "https://c"], "低权威低分那条要滤掉")
    }

    func testSortsByScoreThenDedupesThenLimits() {
        let hits = [hit("https://a", score: 1.5, authority: 0),
                    hit("https://b", score: 3.0, authority: 0),
                    hit("https://a", score: 2.5, authority: 0),
                    hit("https://c", score: 1.6, authority: 0),
                    hit("https://d", score: 1.7, authority: 0)]
        let picked = PagePicker.pick(from: hits)
        XCTAssertEqual(picked.map(\.url), ["https://b", "https://a", "https://d"], "降序 + 去重 + 取 3")
    }

    func testNoHitsIsEmpty() {
        XCTAssertTrue(PagePicker.pick(from: []).isEmpty)
    }
}

final class AgentPromptsTests: XCTestCase {

    func testDraftPromptCarriesSchemaAndRules() {
        let messages = AgentPrompts.draftMessages(request: "冰岛人口",
                                                  materials: [AgentMaterial(title: "维基", url: "https://x", text: "39 万人")])
        XCTAssertEqual(messages.count, 2)
        let system = messages[0].content
        for key in ["\"title\"", "\"sections\"", "\"relations\"", "lead", "supports", "不要表格"] {
            XCTAssertTrue(system.contains(key), "提示词缺 \(key)")
        }
        let user = messages[1].content
        XCTAssertTrue(user.contains("冰岛人口"))
        XCTAssertTrue(user.contains("### 来源 1：维基"))
        XCTAssertTrue(user.contains("39 万人"))
    }

    func testMaterialsAreTruncated() {
        let long = String(repeating: "字", count: AgentMaterial.maxChars + 500)
        let user = AgentPrompts.draftUser(request: "x", materials: [AgentMaterial(title: "长页", text: long)])
        XCTAssertTrue(user.contains("…（后略）"))
        XCTAssertLessThan(user.count, AgentMaterial.maxChars + 500)
    }

    func testNoMaterialSaysSoInsteadOfFaking() {
        let user = AgentPrompts.draftUser(request: "x", materials: [])
        XCTAssertTrue(user.contains("没有检索到任何素材"))
        XCTAssertTrue(user.contains("不要编造出处"))
    }

    func testRepairMessagesCarryIssues() {
        let messages = AgentPrompts.repairMessages(previousJSON: "{}", issues: [.relationsEmpty])
        XCTAssertEqual(messages.count, 3)
        XCTAssertTrue(messages[2].content.contains("relations"))
    }
}

// MARK: - 取消读数（§5.4）

final class AgentRunSummaryTests: XCTestCase {

    func testListsOnlyWhatActuallyHappened() {
        let text = AgentRunSummary.cancelled(searches: 3, fetches: 0, chats: 1)
        XCTAssertTrue(text.contains("3 次检索"))
        XCTAssertTrue(text.contains("1 次模型调用"), "规划和成稿都算 chat，不能写成「成稿请求」")
        XCTAssertFalse(text.contains("读取"), "没读过页面就别报 0 次读取")
    }

    func testSaysSoWhenNothingWasSent() {
        let text = AgentRunSummary.cancelled(searches: 0, fetches: 0, chats: 0)
        XCTAssertTrue(text.contains("已取消"))
        XCTAssertTrue(text.contains("还没发出任何请求"))
    }
}
