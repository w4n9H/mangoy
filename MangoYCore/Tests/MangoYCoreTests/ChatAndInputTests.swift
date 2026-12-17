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

    func testToolsAreSentAsNativeFunctionSchemas() async throws {
        let http = FakeHTTP(reply)
        let schema = ToolSchema(name: "fetch", description: "读网页", parameters: [
            "type": .string("object"),
            "properties": .object(["url": .object(["type": .string("string")])]),
            "required": .array([.string("url")]),
            "additionalProperties": .bool(false),
        ])
        _ = try await client(http).complete([], options: .init(tools: [schema]))
        let json = http.sentJSON()
        let tools = json["tools"] as? [[String: Any]]
        XCTAssertEqual(tools?.count, 1)
        XCTAssertEqual(tools?.first?["type"] as? String, "function")
        let function = tools?.first?["function"] as? [String: Any]
        XCTAssertEqual(function?["name"] as? String, "fetch")
        XCTAssertEqual(function?["description"] as? String, "读网页")
        let parameters = function?["parameters"] as? [String: Any]
        XCTAssertEqual(parameters?["type"] as? String, "object")
        XCTAssertEqual(parameters?["required"] as? [String], ["url"])
        XCTAssertEqual(parameters?["additionalProperties"] as? Bool, false)
    }

    func testNoToolsFieldWhenToolsEmpty() async throws {
        let http = FakeHTTP(reply)
        _ = try await client(http).complete([], options: .init())
        XCTAssertNil(http.sentJSON()["tools"])
    }

    func testParsesNativeToolCalls() async throws {
        let body = #"""
        {"model":"deepseek-flash","choices":[{"message":{"role":"assistant","content":"","reasoning_content":"要读页面",
        "tool_calls":[{"id":"call_1","type":"function","function":{"name":"fetch","arguments":"{\"url\":\"https://example.com\"}"}},
                      {"id":"call_2","type":"function","function":{"name":"done","arguments":"{}"}}]}}],
         "usage":{"prompt_tokens":10,"completion_tokens":5}}
        """#
        let result = try await client(FakeHTTP(body)).complete([], options: .init())
        XCTAssertEqual(result.content, "")
        XCTAssertEqual(result.reasoning, "要读页面")
        XCTAssertEqual(result.toolCalls, [
            ChatToolCall(id: "call_1", name: "fetch", arguments: #"{"url":"https://example.com"}"#),
            ChatToolCall(id: "call_2", name: "done", arguments: "{}"),
        ])
    }

    func testToolLoopMessagesRoundTripNativeFields() async throws {
        let http = FakeHTTP(#"{"choices":[{"message":{"role":"assistant","content":"","reasoning_content":"想","tool_calls":[{"id":"call_1","type":"function","function":{"name":"fetch","arguments":"{\"url\":\"https://a.com\"}"}}]}}]}"#)
        let messages = [
            ChatMessage(role: .user, content: "hi"),
            ChatMessage(toolCalls: [ChatToolCall(id: "call_1", name: "fetch", arguments: #"{"url":"https://a.com"}"#)],
                        content: "", reasoning: "想"),
            ChatMessage(toolCallID: "call_1", content: #"{"ok":true}"#),
        ]
        _ = try await client(http).complete(messages, options: .init())
        let sent = http.sentJSON()["messages"] as? [[String: Any]] ?? []
        XCTAssertEqual(sent.count, 3)
        XCTAssertNil(sent[0]["reasoning_content"])
        XCTAssertEqual(sent[1]["role"] as? String, "assistant")
        XCTAssertEqual(sent[1]["reasoning_content"] as? String, "想")
        let calls = sent[1]["tool_calls"] as? [[String: Any]]
        XCTAssertEqual(calls?.first?["id"] as? String, "call_1")
        XCTAssertEqual(calls?.first?["type"] as? String, "function")
        XCTAssertEqual((calls?.first?["function"] as? [String: Any])?["name"] as? String, "fetch")
        XCTAssertEqual(sent[2]["role"] as? String, "tool")
        XCTAssertEqual(sent[2]["tool_call_id"] as? String, "call_1")
        XCTAssertEqual(sent[2]["content"] as? String, #"{"ok":true}"#)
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

// MARK: - 提示词

final class AgentPromptsTests: XCTestCase {

    func testSystemPromptPointsAtToolsFieldAndTeachesCanvas() {
        let system = AgentPrompts.system
        for key in ["`tools`", "create_canvas", "fetch", "search", "read",
                    "各 10 次以内", "lead", "supports", "不要表格", "unknown_field", "20 块"] {
            XCTAssertTrue(system.contains(key), "system prompt 缺 \(key)")
        }
        // 工具定义（含参数 schema）只走请求的 tools 字段，不在提示词里手写 JSON 清单
        XCTAssertFalse(system.contains("## 工具"))
        XCTAssertFalse(system.contains(#""sections""#))
        XCTAssertFalse(system.contains(#""relations""#))
        // 块数由内容决定：不再写死 6–9 块 / 2000 字 / 至少 3 条边
        XCTAssertFalse(system.contains("2000"))
        XCTAssertFalse(system.contains("200 字"))
    }

    func testUserMessageCarriesRawInputAndCanvas() {
        let user = AgentPrompts.user(input: "https://example.com/a 分析一下这个文章",
                                     canvas: "画布「x」\n1 块，0 关系",
                                     prior: "【前情】…")
        XCTAssertTrue(user.contains("https://example.com/a 分析一下这个文章"), "用户原话原样进 user 消息")
        XCTAssertTrue(user.contains("【当前画布】"), "有画布时带摘要")
        XCTAssertTrue(user.contains("【前情】"))
    }

    func testUserMessageSaysNoCanvasWhenAbsent() {
        let user = AgentPrompts.user(input: "冰岛人口", canvas: nil)
        XCTAssertTrue(user.contains("冰岛人口"))
        XCTAssertTrue(user.contains("没有画布"))
        XCTAssertTrue(user.contains("create_canvas"))
    }

    /// 用户选了空画布（刚 ⌘N）再输入：提示词要说清「写进这张，不要另建」。
    func testUserMessageMarksEmptySelectedCanvasAsTarget() {
        let summary = CanvasSummary.render(
            CanvasSnapshot(canvasID: CanvasID(), title: "画布 2", size: TestRig.canvasSize,
                           items: [], relations: []),
            aliases: CanvasAliasTable())
        let user = AgentPrompts.user(input: "做一张画布", canvas: summary, canvasIsEmpty: true)
        XCTAssertTrue(user.contains("【当前画布】"))
        XCTAssertTrue(user.contains("画布 2"))
        XCTAssertTrue(user.contains("不要另建画布"))
        XCTAssertFalse(user.contains("没有画布"))
    }
}

// MARK: - 取消读数（§5.4）

final class AgentRunSummaryTests: XCTestCase {

    func testListsOnlyWhatActuallyHappened() {
        let text = AgentRunSummary.cancelled(searches: 3, fetches: 0, chats: 1)
        XCTAssertTrue(text.contains("3 次检索"))
        XCTAssertTrue(text.contains("1 次模型调用"))
        XCTAssertFalse(text.contains("读取"), "没读过页面就别报 0 次读取")
    }

    func testSaysSoWhenNothingWasSent() {
        let text = AgentRunSummary.cancelled(searches: 0, fetches: 0, chats: 0)
        XCTAssertTrue(text.contains("已取消"))
        XCTAssertTrue(text.contains("还没发出任何请求"))
    }
}

// MARK: - 工具定义（请求 tools）

final class AgentToolSchemasTests: XCTestCase {

    func testCoversEveryLoopToolInOrder() {
        XCTAssertEqual(AgentToolSchemas.all.map(\.name), LoopTool.allCases.map(\.rawValue))
        XCTAssertEqual(AgentToolSchemas.all.map(\.name),
                       ["canvas", "create_canvas", "read", "ls", "grep", "search", "fetch", "ask", "done"])
        XCTAssertEqual(Set(AgentToolSchemas.all.map(\.name)).count, AgentToolSchemas.all.count)
    }

    func testEverySchemaIsClosedObjectWithConsistentRequired() throws {
        for schema in AgentToolSchemas.all {
            let params = schema.parameters
            XCTAssertEqual(params["type"]?.stringValue, "object", "\(schema.name) 顶层必须是 object")
            XCTAssertEqual(params["additionalProperties"]?.boolValue, false, "\(schema.name) 必须关闭额外字段")
            XCTAssertFalse(schema.description.isEmpty, "\(schema.name) 缺 description")
            let properties = try XCTUnwrap(params["properties"]?.objectValue, "\(schema.name) 缺 properties")
            let required = (params["required"]?.arrayValue ?? []).compactMap(\.stringValue)
            for key in required {
                XCTAssertNotNil(properties[key], "\(schema.name) required 的 \(key) 没在 properties 里")
            }
        }
    }

    func testCreateCanvasSchemaMatchesDraftShape() throws {
        let schema = try XCTUnwrap(AgentToolSchemas.all.first { $0.name == "create_canvas" })
        let params = schema.parameters
        let required = (params["required"]?.arrayValue ?? []).compactMap(\.stringValue)
        XCTAssertEqual(required, ["title", "tags", "sections", "relations"])
        let properties = try XCTUnwrap(params["properties"]?.objectValue)

        let sections = try XCTUnwrap(properties["sections"]?.objectValue)
        XCTAssertEqual(sections["type"]?.stringValue, "array")
        let sectionItem = try XCTUnwrap(sections["items"]?.objectValue)
        let sectionProps = try XCTUnwrap(sectionItem["properties"]?.objectValue)
        XCTAssertEqual(Set(sectionProps.keys), ["text", "shape", "tint", "role"])
        XCTAssertEqual(sectionItem["additionalProperties"]?.boolValue, false)
        XCTAssertEqual(Set((sectionItem["required"]?.arrayValue ?? []).compactMap(\.stringValue)),
                       ["text", "shape", "tint", "role"])
        XCTAssertEqual(sectionProps["shape"]?.objectValue?["enum"]?.arrayValue?.compactMap(\.stringValue),
                       BlockShape.allCases.map(\.rawValue))
        XCTAssertEqual(sectionProps["tint"]?.objectValue?["enum"]?.arrayValue?.compactMap(\.stringValue),
                       BlockTint.allCases.map(\.rawValue))
        XCTAssertEqual(sectionProps["role"]?.objectValue?["enum"]?.arrayValue?.compactMap(\.stringValue),
                       DraftRole.allCases.map(\.rawValue))

        let relations = try XCTUnwrap(properties["relations"]?.objectValue)
        let relationItem = try XCTUnwrap(relations["items"]?.objectValue)
        let relationProps = try XCTUnwrap(relationItem["properties"]?.objectValue)
        XCTAssertEqual(relationProps["from"]?.objectValue?["type"]?.stringValue, "integer")
        XCTAssertEqual(relationProps["to"]?.objectValue?["type"]?.stringValue, "integer")
        XCTAssertEqual(relationProps["label"]?.objectValue?["enum"]?.arrayValue?.compactMap(\.stringValue),
                       RelationLabel.allCases.map(\.rawValue))
    }

    func testCanvasSchemaCoversEveryOpAndExplicitNullSource() throws {
        let schema = try XCTUnwrap(AgentToolSchemas.all.first { $0.name == "canvas" })
        let properties = try XCTUnwrap(schema.parameters["properties"]?.objectValue)
        let types = try XCTUnwrap(properties["type"]?.objectValue?["enum"]?.arrayValue?.compactMap(\.stringValue))
        XCTAssertEqual(types, ["get", "update_text", "rename_block", "set_style", "add_block",
                               "delete_block", "add_relation", "remove_relation", "done"])
        XCTAssertNotNil(properties["summary"], "done 的 summary 字段要进 schema")
        XCTAssertNotNil(properties["font_scale"])
        XCTAssertNotNil(properties["align"])
        let source = try XCTUnwrap(properties["source"]?.objectValue)
        XCTAssertEqual(source["type"]?.arrayValue?.compactMap(\.stringValue), ["object", "null"])
        XCTAssertEqual(Set((source["properties"]?.objectValue ?? [:]).keys), ["url", "path"])
        XCTAssertEqual(source["additionalProperties"]?.boolValue, false)
    }
}
