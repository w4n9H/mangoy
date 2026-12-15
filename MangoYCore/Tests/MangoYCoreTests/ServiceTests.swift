import XCTest
@testable import MangoYCore

/// P5.2a：本地能力开放的纯处理器（§7.1 #23–#27）。不启监听，模型用脚本化 completer。
@MainActor
final class ServiceTests: XCTestCase {
    // MARK: - Rig 与辅助

    private struct Rig {
        let root: URL
        let store: CanvasStore
        let projection: Projection
        let log: CallLogStore
    }

    private func makeRig() throws -> Rig {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("mangoy-service-\(UUID().uuidString)", isDirectory: true)
        let config = PersistenceConfig(
            logRoot: root.appendingPathComponent("store", isDirectory: true),
            databaseURL: root.appendingPathComponent("store/mangoy.db")
        )
        let store = try CanvasStore.open(config)
        let projection = try Projection(databaseURL: config.databaseURL)
        let log = CallLogStore(url: root.appendingPathComponent("service/calls.jsonl"))
        return Rig(root: root, store: store, projection: projection, log: log)
    }

    private func prepare(_ rig: Rig) throws {
        XCTAssertEqual(try SearchIndex.prepare(projection: rig.projection), .ready)
    }

    @discardableResult
    private func addCanvas(
        _ rig: Rig,
        title: String,
        text: String,
        tags: [String] = [],
        archived: Bool = false
    ) throws -> CanvasID {
        let canvas = try TestRig.canvas(rig.store, title: title)
        _ = try TestRig.block(rig.store, canvas: canvas, text: text)
        if !tags.isEmpty {
            _ = try rig.store.apply(.setCanvasTags(canvas, tags), now: TestRig.t0)
        }
        if archived {
            _ = try rig.store.apply(.archiveCanvas(canvas, true), now: TestRig.t0)
        }
        return canvas
    }

    @discardableResult
    private func addBlock(_ store: CanvasStore, canvas: CanvasID, index: Int, text: String) throws -> BlockID {
        let frame = Frame(x: 100 + CGFloat(index) * 400, y: 100, width: 320, height: 180)
        let result = try store.apply(
            .addBlock(canvas: canvas, kind: .text, frame: frame, title: nil, text: text, source: nil),
            now: TestRig.t0
        )
        return BlockID(raw: try XCTUnwrap(result.newID))
    }

    private func makeService(
        _ rig: Rig,
        token: ServiceToken,
        config: ServiceConfig = .default,
        ragConfig: @escaping @Sendable () -> RAGConfig = { .default },
        completer: @escaping @Sendable () throws -> TextCompleter = {
            throw RAGError.modelUnavailable("未配置模型 key")
        },
        version: String = "0.0.4"
    ) -> LocalService {
        LocalService(
            store: rig.store,
            log: rig.log,
            token: token,
            config: config,
            version: version,
            ragConfig: ragConfig,
            completerProvider: completer,
            now: { TestRig.t0 }
        )
    }

    private func jsonData(_ body: Any) -> Data {
        (try? JSONSerialization.data(withJSONObject: body)) ?? Data()
    }

    private func request(
        _ method: String,
        _ path: String,
        token: String? = nil,
        body: Any? = nil,
        headers: [String: String] = [:]
    ) -> HTTPRequest {
        var all = headers
        if let token { all["Authorization"] = "Bearer \(token)" }
        return HTTPRequest(
            method: method,
            path: path,
            headers: all,
            body: body.map(jsonData) ?? Data()
        )
    }

    private func json(_ response: HTTPResponse) -> [String: Any] {
        (response.jsonObject ?? [:])
    }

    private func errorCode(_ response: HTTPResponse) -> String? {
        ((json(response)["error"] as? [String: Any])?["code"] as? String)
    }

    private func chatSuccess(_ content: String, model: String? = nil) -> Result<ChatReply, Error> {
        .success(ChatReply(
            content: content,
            reasoning: nil,
            usage: ChatUsage(promptTokens: 10, completionTokens: 5),
            model: model
        ))
    }

    private func gateReply(_ entries: [(id: Int, relevant: Bool, score: Int)]) -> Result<ChatReply, Error> {
        let judgments: [[String: Any]] = entries.map {
            ["id": $0.id, "relevant": $0.relevant, "score": $0.score]
        }
        let data = try! JSONSerialization.data(withJSONObject: ["judgments": judgments])
        return chatSuccess(String(data: data, encoding: .utf8)!)
    }

    private func answerReply(_ answer: String, verdict: String = "answered") -> Result<ChatReply, Error> {
        let object: [String: Any] = ["verdict": verdict, "answer": answer, "conflicts": []]
        let data = try! JSONSerialization.data(withJSONObject: object)
        return chatSuccess(String(data: data, encoding: .utf8)!)
    }

    /// 脚本化 completer：按顺序回话，并记录每次调用的 messages / options。
    private final class ScriptedCompleter: TextCompleter, @unchecked Sendable {
        private let lock = NSLock()
        private let responses: [Result<ChatReply, Error>]
        private var recorded: [(messages: [ChatMessage], options: ChatClient.Options)] = []

        init(_ responses: [Result<ChatReply, Error>]) {
            self.responses = responses
        }

        var callCount: Int {
            lock.lock()
            defer { lock.unlock() }
            return recorded.count
        }

        var options: [ChatClient.Options] {
            lock.lock()
            defer { lock.unlock() }
            return recorded.map(\.options)
        }

        func complete(_ messages: [ChatMessage], options: ChatClient.Options) async throws -> ChatReply {
            let response = recordAndNext(messages, options: options)
            return try response.get()
        }

        private func recordAndNext(_ messages: [ChatMessage], options: ChatClient.Options) -> Result<ChatReply, Error> {
            lock.lock()
            defer { lock.unlock() }
            let index = recorded.count
            recorded.append((messages, options))
            if index < responses.count { return responses[index] }
            return .failure(RAGError.modelFailed("脚本没有更多回复"))
        }
    }

    private func assertNoTokenLeak(_ response: HTTPResponse, token: String) {
        XCTAssertFalse(response.bodyText.contains(token), "响应体不应回显 token")
        for (key, value) in response.headers {
            XCTAssertFalse(key.lowercased().contains("authorization"))
            XCTAssertFalse(value.contains(token))
        }
    }

    private func assertCommonHeaders(_ response: HTTPResponse, file: StaticString = #filePath, line: UInt = #line) {
        let headers = Dictionary(uniqueKeysWithValues: response.headers.map { ($0.key.lowercased(), $0.value) })
        XCTAssertEqual(headers["content-type"], "application/json; charset=utf-8", file: file, line: line)
        XCTAssertEqual(headers["cache-control"], "no-store", file: file, line: line)
        XCTAssertEqual(headers["x-content-type-options"], "nosniff", file: file, line: line)
        XCTAssertFalse(headers.keys.contains { $0.hasPrefix("access-control-") }, "不下发 CORS 头", file: file, line: line)
    }

    // MARK: - #23 鉴权 + health 免 token

    func testAuthenticationGuardsEndpointsAndHealthIsOpen() async throws {
        let rig = try makeRig()
        defer { try? FileManager.default.removeItem(at: rig.root) }
        _ = try addCanvas(rig, title: "机密画布", text: "量子纠缠退相干实验记录")
        try prepare(rig)

        let token = ServiceToken(value: "tok-valid-0123456789", issuedAt: TestRig.t0)
        let service = makeService(rig, token: token)

        // health 免 token，只返回版本与 capabilities（无 write）
        let health = await service.handle(request("GET", "/v1/health"))
        XCTAssertEqual(health.status, 200)
        let healthJSON = json(health)
        XCTAssertEqual(healthJSON["ok"] as? Bool, true)
        XCTAssertEqual(healthJSON["app"] as? String, "mangoy")
        XCTAssertEqual(healthJSON["version"] as? String, "0.0.4")
        let capabilities = healthJSON["capabilities"] as? [String: Any]
        XCTAssertEqual(capabilities?["search"] as? Bool, true)
        XCTAssertEqual(capabilities?["ask"] as? Bool, true)
        XCTAssertNil(capabilities?["write"])
        XCTAssertFalse(health.bodyText.contains("量子纠缠"))
        assertNoTokenLeak(health, token: token.value)
        assertCommonHeaders(health)

        // 其余端点：无 token / 非 Bearer / 错 token → 401，且响应体不含任何库内容
        let noAuthSearch = await service.handle(request("POST", "/v1/search", body: ["query": "量子纠缠"]))
        XCTAssertEqual(noAuthSearch.status, 401)
        XCTAssertEqual(errorCode(noAuthSearch), "unauthorized")
        XCTAssertFalse(noAuthSearch.bodyText.contains("量子纠缠"))
        XCTAssertFalse(noAuthSearch.bodyText.contains("机密画布"))
        assertNoTokenLeak(noAuthSearch, token: token.value)
        assertCommonHeaders(noAuthSearch)

        let basic = await service.handle(HTTPRequest(
            method: "POST", path: "/v1/search",
            headers: ["Authorization": "Basic \(token.value)"],
            body: jsonData(["query": "量子纠缠"])
        ))
        XCTAssertEqual(basic.status, 401)

        let wrong = await service.handle(request("POST", "/v1/search", token: "tok-wrong", body: ["query": "量子纠缠"]))
        XCTAssertEqual(wrong.status, 401)
        XCTAssertEqual(errorCode(wrong), "unauthorized")

        let askNoAuth = await service.handle(request("POST", "/v1/ask", body: ["question": "量子纠缠是什么"]))
        XCTAssertEqual(askNoAuth.status, 401)
        XCTAssertFalse(askNoAuth.bodyText.contains("量子纠缠"))
        XCTAssertNil(json(askNoAuth)["answer"])

        // 正确 token → 200；响应与头都不出现 token
        let ok = await service.handle(request("POST", "/v1/search", token: token.value, body: ["query": "量子纠缠"]))
        XCTAssertEqual(ok.status, 200)
        let hits = json(ok)["hits"] as? [[String: Any]]
        XCTAssertEqual(hits?.count, 1)
        XCTAssertEqual(((hits?.first?["canvas"] as? [String: Any])?["title"] as? String), "机密画布")
        assertNoTokenLeak(ok, token: token.value)
        assertCommonHeaders(ok)

        // 重新生成：旧口令立即失效，新口令可用
        let newToken = ServiceToken(value: "tok-new-9876543210", issuedAt: TestRig.t0.addingTimeInterval(60))
        service.update(token: newToken)
        let oldAfterRegen = await service.handle(request("POST", "/v1/search", token: token.value, body: ["query": "量子纠缠"]))
        XCTAssertEqual(oldAfterRegen.status, 401)
        let newAfterRegen = await service.handle(request("POST", "/v1/search", token: newToken.value, body: ["query": "量子纠缠"]))
        XCTAssertEqual(newAfterRegen.status, 200)
    }

    // MARK: - #24 范围

    func testReadScopeRestrictsSearchAskAndRejectsOutOfScopeTags() async throws {
        let rig = try makeRig()
        defer { try? FileManager.default.removeItem(at: rig.root) }
        let tagACanvas = try addCanvas(rig, title: "甲", text: "量子纠缠退相干实验记录", tags: ["知识管理"])
        let tagBCanvas = try addCanvas(rig, title: "乙", text: "海洋台风路径预报", tags: ["Agent"])
        _ = try addCanvas(rig, title: "归档画布", text: "量子纠缠归档暗语", tags: ["知识管理"], archived: true)
        try prepare(rig)

        let tagA = try XCTUnwrap(rig.store.state.tag(named: "知识管理")?.id)
        let tagB = try XCTUnwrap(rig.store.state.tag(named: "Agent")?.id)
        let token = ServiceToken(value: "tok-scope", issuedAt: TestRig.t0)

        // readScope = .tags([A])：只回带 A 的非归档画布
        let scoped = makeService(rig, token: token, config: ServiceConfig(port: 8787, readScope: .tags([tagA])))
        let searchA = await scoped.handle(request("POST", "/v1/search", token: token.value, body: ["query": "量子纠缠"]))
        XCTAssertEqual(searchA.status, 200)
        let hitsA = json(searchA)["hits"] as? [[String: Any]]
        XCTAssertEqual(hitsA?.count, 1)
        XCTAssertEqual(((hitsA?.first?["canvas"] as? [String: Any])?["id"] as? String), tagACanvas.raw.uuidString)
        XCTAssertFalse(searchA.bodyText.contains("乙"))
        XCTAssertFalse(searchA.bodyText.contains("归档"))

        // 请求 tag: B → 403 scope_denied
        let denied = await scoped.handle(request("POST", "/v1/search", token: token.value,
                                                  body: ["query": "海洋台风", "tag": tagB.raw.uuidString]))
        XCTAssertEqual(denied.status, 403)
        XCTAssertEqual(errorCode(denied), "scope_denied")

        // 请求不存在的 tag → 400 unknown_tag
        let unknownTag = await scoped.handle(request("POST", "/v1/search", token: token.value,
                                                     body: ["query": "量子", "tag": UUID().uuidString]))
        XCTAssertEqual(unknownTag.status, 400)
        XCTAssertEqual(errorCode(unknownTag), "unknown_tag")

        // 标签外问题：ask 不命中 → 200 refused/no_hits
        let askOutside = await scoped.handle(request("POST", "/v1/ask", token: token.value, body: ["question": "海洋台风"]))
        XCTAssertEqual(askOutside.status, 200)
        XCTAssertEqual(json(askOutside)["verdict"] as? String, "refused")
        XCTAssertEqual(json(askOutside)["reason"] as? String, "no_hits")
        XCTAssertEqual((json(askOutside)["citations"] as? [Any])?.count, 0)

        // 归档画布永不出现（allActive 也搜不到）
        let allScope = makeService(rig, token: token, config: ServiceConfig(port: 8787, readScope: .allActive))
        let archivedSearch = await allScope.handle(request("POST", "/v1/search", token: token.value, body: ["query": "归档暗语"]))
        XCTAssertEqual(archivedSearch.status, 200)
        XCTAssertEqual((json(archivedSearch)["hits"] as? [[String: Any]])?.count, 0)
        let archivedAsk = await allScope.handle(request("POST", "/v1/ask", token: token.value, body: ["question": "归档暗语"]))
        XCTAssertEqual(json(archivedAsk)["verdict"] as? String, "refused")

        // 两张非归档都在 allActive 下可读；request tag 只收窄
        let allHitsA = await allScope.handle(request("POST", "/v1/search", token: token.value, body: ["query": "量子纠缠"]))
        let hitIDsA = ((json(allHitsA)["hits"] as? [[String: Any]]) ?? []).compactMap {
            ($0["canvas"] as? [String: Any])?["id"] as? String
        }
        XCTAssertEqual(Set(hitIDsA), Set([tagACanvas.raw.uuidString]))
        let hitsB = await allScope.handle(request("POST", "/v1/search", token: token.value, body: ["query": "海洋台风"]))
        let hitIDsB = ((json(hitsB)["hits"] as? [[String: Any]]) ?? []).compactMap {
            ($0["canvas"] as? [String: Any])?["id"] as? String
        }
        XCTAssertEqual(Set(hitIDsB), Set([tagBCanvas.raw.uuidString]))
        // 用 tag B 收窄后，A 的命中不再出现
        let narrowedA = await allScope.handle(request("POST", "/v1/search", token: token.value,
                                                      body: ["query": "量子纠缠", "tag": tagB.raw.uuidString]))
        XCTAssertEqual((json(narrowedA)["hits"] as? [[String: Any]])?.count, 0)
        let narrowedB = await allScope.handle(request("POST", "/v1/search", token: token.value,
                                                      body: ["query": "海洋台风", "tag": tagB.raw.uuidString]))
        let narrowedHits = (json(narrowedB)["hits"] as? [[String: Any]]) ?? []
        XCTAssertEqual(narrowedHits.count, 1)
        XCTAssertEqual(((narrowedHits.first?["canvas"] as? [String: Any])?["id"] as? String), tagBCanvas.raw.uuidString)

        // readScope = .tags([])：search 空、ask refused/no_hits，且不调模型（provider 抛错会变 502）
        let emptyScope = makeService(rig, token: token,
                                     config: ServiceConfig(port: 8787, readScope: .tags([])))
        let emptySearch = await emptyScope.handle(request("POST", "/v1/search", token: token.value, body: ["query": "量子纠缠"]))
        XCTAssertEqual(emptySearch.status, 200)
        XCTAssertEqual((json(emptySearch)["hits"] as? [[String: Any]])?.count, 0)
        let emptyAsk = await emptyScope.handle(request("POST", "/v1/ask", token: token.value, body: ["question": "量子纠缠是什么"]))
        XCTAssertEqual(emptyAsk.status, 200)
        XCTAssertEqual(json(emptyAsk)["verdict"] as? String, "refused")
        XCTAssertEqual(json(emptyAsk)["reason"] as? String, "no_hits")
    }

    // MARK: - #25 HTTP 形状（search / 路由 / 校验 / 限制）

    func testSearchValidationClampAndHTTPEdges() async throws {
        let rig = try makeRig()
        defer { try? FileManager.default.removeItem(at: rig.root) }
        let c1 = try addCanvas(rig, title: "一", text: "证据回链是基本原则")
        _ = try addCanvas(rig, title: "二", text: "证据回链需要可核对")
        _ = try addCanvas(rig, title: "三", text: "证据回链要落到来源")
        try prepare(rig)

        let token = ServiceToken(value: "tok-shape", issuedAt: TestRig.t0)
        let service = makeService(rig, token: token)

        // 缺 query / 空 query / 坏 JSON / 非对象
        let missing = await service.handle(request("POST", "/v1/search", token: token.value, body: ["limit": 5]))
        XCTAssertEqual(missing.status, 400)
        XCTAssertEqual(errorCode(missing), "invalid_query")
        let empty = await service.handle(request("POST", "/v1/search", token: token.value, body: ["query": "   "]))
        XCTAssertEqual(empty.status, 400)
        let badJSON = await service.handle(HTTPRequest(
            method: "POST", path: "/v1/search",
            headers: ["Authorization": "Bearer \(token.value)"],
            body: Data("{not json".utf8)
        ))
        XCTAssertEqual(badJSON.status, 400)
        XCTAssertEqual(errorCode(badJSON), "bad_json")
        let arrayBody = await service.handle(HTTPRequest(
            method: "POST", path: "/v1/search",
            headers: ["Authorization": "Bearer \(token.value)"],
            body: Data("[1,2]".utf8)
        ))
        XCTAssertEqual(arrayBody.status, 400)
        XCTAssertEqual(errorCode(arrayBody), "bad_json")

        // limit 0 → 1；999 → 50（只有 3 条命中）
        let limitZero = await service.handle(request("POST", "/v1/search", token: token.value,
                                                      body: ["query": "证据回链", "limit": 0]))
        XCTAssertEqual(limitZero.status, 200)
        XCTAssertEqual((json(limitZero)["hits"] as? [[String: Any]])?.count, 1)
        let limitHuge = await service.handle(request("POST", "/v1/search", token: token.value,
                                                      body: ["query": "证据回链", "limit": 999]))
        XCTAssertEqual((json(limitHuge)["hits"] as? [[String: Any]])?.count, 3)

        // 响应形状：hits 字段齐 + scope
        let shaped = await service.handle(request("POST", "/v1/search", token: token.value,
                                                   body: ["query": "证据回链", "limit": 20]))
        let hits = (json(shaped)["hits"] as? [[String: Any]]) ?? []
        XCTAssertEqual(hits.count, 3)
        let first = try XCTUnwrap(hits.first)
        XCTAssertNotNil((first["canvas"] as? [String: Any])?["id"] as? String)
        XCTAssertNotNil((first["canvas"] as? [String: Any])?["title"] as? String)
        XCTAssertNotNil(first["block"] as? [String: Any])
        XCTAssertNotNil(first["snippet"] as? String)
        // score 是 1–10 的可观测正整数，且命中按分数不增排序
        let scores = hits.compactMap { ($0["score"] as? NSNumber)?.intValue }
        XCTAssertEqual(scores.count, hits.count)
        for hit in hits {
            let number = try XCTUnwrap(hit["score"] as? NSNumber)
            XCTAssertEqual(number.doubleValue, number.doubleValue.rounded(), "score 应为整数")
            XCTAssertTrue((1...10).contains(number.intValue), "score 应为 1–10 的正整数")
        }
        XCTAssertEqual(scores, scores.sorted(by: >), "命中应按 score 不增排序")
        XCTAssertEqual(scores.first, 10, "最佳命中给 10")
        let allBlockIDs = Set(hits.compactMap { ($0["block"] as? [String: Any])?["id"] as? String })
        let c1BlockID = try XCTUnwrap(rig.store.blocks(in: c1).first).id.raw.uuidString
        XCTAssertTrue(allBlockIDs.contains(c1BlockID))
        let scope = json(shaped)["scope"] as? [String: Any]
        XCTAssertEqual(scope?["canvasCount"] as? Int, 3)
        XCTAssertEqual(scope?["description"] as? String, "全部非归档画布")

        // 未知路径 404；错方法 405 + Allow；POST /v1/health 405
        let notFound = await service.handle(request("GET", "/v1/nope", token: token.value))
        XCTAssertEqual(notFound.status, 404)
        XCTAssertEqual(errorCode(notFound), "not_found")
        let writePath = await service.handle(request("POST", "/v1/canvases/\(c1.raw.uuidString)/blocks",
                                                     token: token.value, body: ["text": "x"]))
        XCTAssertEqual(writePath.status, 404)

        let wrongAskMethod = await service.handle(request("GET", "/v1/ask", token: token.value))
        XCTAssertEqual(wrongAskMethod.status, 405)
        XCTAssertEqual(errorCode(wrongAskMethod), "method_not_allowed")
        XCTAssertEqual(wrongAskMethod.headers["Allow"], "POST")
        let wrongSearchMethod = await service.handle(request("GET", "/v1/search", token: token.value))
        XCTAssertEqual(wrongSearchMethod.status, 405)
        XCTAssertEqual(wrongSearchMethod.headers["Allow"], "POST")
        let wrongHealthMethod = await service.handle(request("POST", "/v1/health", body: ["x": 1]))
        XCTAssertEqual(wrongHealthMethod.status, 405)
        XCTAssertEqual(wrongHealthMethod.headers["Allow"], "GET")

        // body > 64 KB → 413
        let hugeQuery = String(repeating: "长", count: 70_000)
        let huge = await service.handle(HTTPRequest(
            method: "POST", path: "/v1/search",
            headers: ["Authorization": "Bearer \(token.value)"],
            body: jsonData(["query": hugeQuery])
        ))
        XCTAssertEqual(huge.status, 413)
        XCTAssertEqual(errorCode(huge), "payload_too_large")
    }

    // MARK: - #25 /v1/search score 可观测（1–10 正整数，按本次命中内相对强度）

    func testSearchScoreIsObservablePositiveInteger() async throws {
        let rig = try makeRig()
        defer { try? FileManager.default.removeItem(at: rig.root) }
        _ = try addCanvas(rig, title: "弱命中", text: "证据回链是基本原则")
        _ = try addCanvas(rig, title: "强命中", text: """
        证据回链是基本原则。证据回链要求可核对，证据回链也要可追溯。
        每次写结论都要给出证据回链，方便读者核对。
        """)
        try prepare(rig)

        let token = ServiceToken(value: "tok-score", issuedAt: TestRig.t0)
        let service = makeService(rig, token: token)
        let response = await service.handle(request("POST", "/v1/search", token: token.value,
                                                   body: ["query": "证据回链", "limit": 20]))
        XCTAssertEqual(response.status, 200)
        let hits = (json(response)["hits"] as? [[String: Any]]) ?? []
        XCTAssertEqual(hits.count, 2)
        let scores: [Int] = hits.compactMap { hit in
            guard let number = hit["score"] as? NSNumber else { return nil }
            XCTAssertEqual(number.doubleValue, number.doubleValue.rounded(), "score 必须是整数")
            return number.intValue
        }
        XCTAssertEqual(scores.count, hits.count)
        XCTAssertTrue(scores.allSatisfy { (1...10).contains($0) }, "score 必须是 1–10 的正整数")
        XCTAssertEqual(scores, scores.sorted(by: >), "命中按 score 不增排序")
        XCTAssertEqual(scores.first, 10, "最相关的命中给 10")
        XCTAssertLessThan(scores.last ?? 10, 10, "弱命中应低于 10")
        XCTAssertGreaterThanOrEqual(scores.last ?? 0, 1, "最低也为 1")
    }

    // MARK: - #25 /v1/ask 形状、拒答与忽略覆盖字段

    func testAskAnsweredRefusalsAndIgnoredOverrides() async throws {
        let rig = try makeRig()
        defer { try? FileManager.default.removeItem(at: rig.root) }
        _ = try addCanvas(rig, title: "原则画布", text: "证据回链是基本原则")
        try prepare(rig)

        let token = ServiceToken(value: "tok-ask", issuedAt: TestRig.t0)

        // answered：额外覆盖字段被忽略（按本机 ragConfig 走 flash / 阈值 6）
        let completer = ScriptedCompleter([
            gateReply([(id: 1, relevant: true, score: 8)]),
            answerReply("原则一 [1]")
        ])
        let rag = RAGConfig(answerModel: DeepSeekClient.Model.flash.rawValue,
                            gateModel: DeepSeekClient.Model.flash.rawValue,
                            gateThreshold: 6)
        let service = makeService(rig, token: token, ragConfig: { rag }, completer: { completer })
        let answered = await service.handle(request(
            "POST", "/v1/ask", token: token.value,
            body: [
                "question": "我写过哪些关于证据回链的原则？",
                "threshold": 0,
                "model": DeepSeekClient.Model.pro.rawValue,
                "gateEnabled": false,
                "gateModel": DeepSeekClient.Model.pro.rawValue
            ]
        ))
        XCTAssertEqual(answered.status, 200)
        let answerJSON = json(answered)
        XCTAssertEqual(answerJSON["verdict"] as? String, "answered")
        XCTAssertEqual(answerJSON["answer"] as? String, "原则一 [1]")
        let citations = answerJSON["citations"] as? [[String: Any]]
        XCTAssertEqual(citations?.count, 1)
        XCTAssertEqual(citations?.first?["index"] as? Int, 1)
        XCTAssertEqual((citations?.first?["canvas"] as? [String: Any])?["title"] as? String, "原则画布")
        let gate = answerJSON["gate"] as? [String: Any]
        XCTAssertEqual(gate?["judged"] as? Int, 1)
        XCTAssertEqual(gate?["kept"] as? Int, 1)
        XCTAssertEqual(gate?["threshold"] as? Int, 6)
        XCTAssertNotNil(answerJSON["conflicts"])
        XCTAssertNotNil(answerJSON["usage"])
        XCTAssertEqual(answerJSON["model"] as? String, DeepSeekClient.Model.flash.rawValue)
        XCTAssertNotNil(answerJSON["scope"])
        // 覆盖字段没生效：裁判与回答都用本机配置的 flash 模型，且确实走了裁判（2 次调用）
        XCTAssertEqual(completer.callCount, 2)
        XCTAssertEqual(completer.options.first?.model, DeepSeekClient.Model.flash.rawValue)
        XCTAssertEqual(completer.options.last?.model, DeepSeekClient.Model.flash.rawValue)
        assertCommonHeaders(answered)

        // question 空白 / 超 2000 字 → 400
        let blank = await service.handle(request("POST", "/v1/ask", token: token.value, body: ["question": "  \n "]))
        XCTAssertEqual(blank.status, 400)
        let missingQuestion = await service.handle(request("POST", "/v1/ask", token: token.value, body: [:]))
        XCTAssertEqual(missingQuestion.status, 400)
        let tooLong = await service.handle(request("POST", "/v1/ask", token: token.value,
                                                    body: ["question": String(repeating: "问", count: 2001)]))
        XCTAssertEqual(tooLong.status, 400)
        XCTAssertEqual(errorCode(tooLong), "invalid_question")
        let badJSON = await service.handle(HTTPRequest(
            method: "POST", path: "/v1/ask",
            headers: ["Authorization": "Bearer \(token.value)"],
            body: Data("nope".utf8)
        ))
        XCTAssertEqual(badJSON.status, 400)
        XCTAssertEqual(errorCode(badJSON), "bad_json")

        // 零命中 → 200 refused/no_hits，不调模型
        let zeroCompleter = ScriptedCompleter([])
        let zeroService = makeService(rig, token: token, completer: { zeroCompleter })
        let noHits = await zeroService.handle(request("POST", "/v1/ask", token: token.value, body: ["question": "海洋台风"]))
        XCTAssertEqual(noHits.status, 200)
        XCTAssertEqual(json(noHits)["verdict"] as? String, "refused")
        XCTAssertEqual(json(noHits)["reason"] as? String, "no_hits")
        XCTAssertEqual((json(noHits)["citations"] as? [Any])?.count, 0)
        XCTAssertEqual(zeroCompleter.callCount, 0)
        XCTAssertNil(json(noHits)["gate"])

        // 裁判全不通过 → 200 refused/no_relevant，带 gate（kept 0）
        let noRelevantCompleter = ScriptedCompleter([gateReply([(id: 1, relevant: false, score: 2)])])
        let noRelevantService = makeService(rig, token: token, completer: { noRelevantCompleter })
        let noRelevant = await noRelevantService.handle(request("POST", "/v1/ask", token: token.value, body: ["question": "证据回链"]))
        XCTAssertEqual(noRelevant.status, 200)
        XCTAssertEqual(json(noRelevant)["verdict"] as? String, "refused")
        XCTAssertEqual(json(noRelevant)["reason"] as? String, "no_relevant")
        let noRelevantGate = json(noRelevant)["gate"] as? [String: Any]
        XCTAssertEqual(noRelevantGate?["kept"] as? Int, 0)
        XCTAssertEqual(noRelevantCompleter.callCount, 1)

        // 模型判 insufficient → 200 refused/insufficient
        let insufficientCompleter = ScriptedCompleter([
            gateReply([(id: 1, relevant: true, score: 9)]),
            answerReply("依据不足", verdict: "insufficient")
        ])
        let insufficientService = makeService(rig, token: token, completer: { insufficientCompleter })
        let insufficient = await insufficientService.handle(request("POST", "/v1/ask", token: token.value, body: ["question": "证据回链"]))
        XCTAssertEqual(insufficient.status, 200)
        XCTAssertEqual(json(insufficient)["verdict"] as? String, "refused")
        XCTAssertEqual(json(insufficient)["reason"] as? String, "insufficient")

        // 引用越界 → 200 refused/no_valid_citations
        let noCitationCompleter = ScriptedCompleter([
            gateReply([(id: 1, relevant: true, score: 9)]),
            answerReply("凭空一句 [9]")
        ])
        let noCitationService = makeService(rig, token: token, completer: { noCitationCompleter })
        let noCitation = await noCitationService.handle(request("POST", "/v1/ask", token: token.value, body: ["question": "证据回链"]))
        XCTAssertEqual(noCitation.status, 200)
        XCTAssertEqual(json(noCitation)["verdict"] as? String, "refused")
        XCTAssertEqual(json(noCitation)["reason"] as? String, "no_valid_citations")

        // 模型故障 / 无 key → 502 model_failed
        let failingCompleter = ScriptedCompleter([.failure(RAGError.modelFailed("断网"))])
        let failingService = makeService(rig, token: token, completer: { failingCompleter })
        let modelFailed = await failingService.handle(request("POST", "/v1/ask", token: token.value, body: ["question": "证据回链"]))
        XCTAssertEqual(modelFailed.status, 502)
        XCTAssertEqual(errorCode(modelFailed), "model_failed")
        // 默认 completer provider 抛 modelUnavailable → 502 model_failed
        let unavailable = makeService(rig, token: token)
        let unavailableResponse = await unavailable.handle(request("POST", "/v1/ask", token: token.value, body: ["question": "证据回链"]))
        XCTAssertEqual(unavailableResponse.status, 502)
        XCTAssertEqual(errorCode(unavailableResponse), "model_failed")
    }

    // MARK: - #26 调用记录：每个结果各一条、字段齐、token 永不落盘

    func testCallLogRecordsEveryOutcomeAndNeverStoresToken() async throws {
        let rig = try makeRig()
        defer { try? FileManager.default.removeItem(at: rig.root) }
        _ = try addCanvas(rig, title: "原则画布", text: "证据回链是基本原则")
        try prepare(rig)

        let token = ServiceToken(value: "tok-secret-ABCDEF123456", issuedAt: TestRig.t0)
        let completer = ScriptedCompleter([
            gateReply([(id: 1, relevant: true, score: 8)]),
            answerReply("原则一 [1]")
        ])
        let service = makeService(rig, token: token, completer: { completer })

        // 成功 search（带 X-MangoY-Client）
        let search = await service.handle(request("POST", "/v1/search", token: token.value,
                                                   body: ["query": "证据回链"], headers: ["X-MangoY-Client": "TestApp"]))
        XCTAssertEqual(search.status, 200)
        // 成功 ask answered
        let answered = await service.handle(request("POST", "/v1/ask", token: token.value,
                                                     body: ["question": "证据回链原则"], headers: ["X-MangoY-Client": "TestApp"]))
        XCTAssertEqual(answered.status, 200)
        // ask refused（零命中）
        let refused = await service.handle(request("POST", "/v1/ask", token: token.value,
                                                    body: ["question": "海洋台风"], headers: ["User-Agent": "curl/8.4.0"]))
        XCTAssertEqual(refused.status, 200)
        // 401（不记 query、不解析 body）
        let unauthorized = await service.handle(request("POST", "/v1/search", body: ["query": "不应记录"], headers: ["User-Agent": "curl/8.4.0"]))
        XCTAssertEqual(unauthorized.status, 401)
        // 403（scope_denied）：允许读取只有「甲标签」，请求「乙标签」
        let taggedA = try TestRig.canvas(rig.store, title: "甲")
        _ = try rig.store.apply(.setCanvasTags(taggedA, ["甲标签"]), now: TestRig.t0)
        let tagAllowed = try XCTUnwrap(rig.store.state.tag(named: "甲标签")?.id)
        let taggedB = try TestRig.canvas(rig.store, title: "乙")
        _ = try rig.store.apply(.setCanvasTags(taggedB, ["乙标签"]), now: TestRig.t0)
        let tagOther = try XCTUnwrap(rig.store.state.tag(named: "乙标签")?.id)
        let scopedService = makeService(
            rig, token: token,
            config: ServiceConfig(port: 8787, readScope: .tags([tagAllowed])),
            completer: { completer }
        )
        let scopeDenied = await scopedService.handle(request("POST", "/v1/search", token: token.value,
                                                              body: ["query": "证据回链", "tag": tagOther.raw.uuidString]))
        XCTAssertEqual(scopeDenied.status, 403)
        // 400（坏 JSON）
        let badRequest = await service.handle(HTTPRequest(
            method: "POST", path: "/v1/search",
            headers: ["Authorization": "Bearer \(token.value)"],
            body: Data("{bad".utf8)
        ))
        XCTAssertEqual(badRequest.status, 400)
        // 404
        let notFound = await service.handle(request("GET", "/v1/nope", token: token.value))
        XCTAssertEqual(notFound.status, 404)

        let calls = await rig.log.all()
        XCTAssertGreaterThanOrEqual(calls.count, 7)
        for call in calls {
            XCTAssertFalse(call.client.isEmpty)
            XCTAssertFalse(call.scope.isEmpty)
            XCTAssertNotNil(call.detail)
            XCTAssertGreaterThanOrEqual(call.durationMS, 0)
        }
        // 顺序核对（按时间正序写入）
        let searchCall = try XCTUnwrap(calls.first { $0.kind == .search && $0.outcome == .ok })
        XCTAssertEqual(searchCall.client, "TestApp")
        XCTAssertEqual(searchCall.query, "证据回链")
        XCTAssertEqual(searchCall.scope, "全部非归档画布")
        XCTAssertEqual(searchCall.detail, "1 条命中")

        let answeredCall = try XCTUnwrap(calls.first { $0.kind == .ask && $0.outcome == .ok })
        XCTAssertEqual(answeredCall.client, "TestApp")
        XCTAssertEqual(answeredCall.query, "证据回链原则")
        XCTAssertTrue(answeredCall.detail?.contains("回答") ?? false)

        let refusedCall = try XCTUnwrap(calls.first { $0.kind == .ask && $0.outcome == .refused })
        XCTAssertEqual(refusedCall.client, "curl")
        XCTAssertEqual(refusedCall.query, "海洋台风")
        XCTAssertTrue(refusedCall.detail?.contains("拒答") ?? false)

        let deniedCall = try XCTUnwrap(calls.first { $0.kind == .search && $0.outcome == .denied && $0.detail == "401 口令无效" })
        XCTAssertNil(deniedCall.query, "401 不解析 body、不记 query")
        XCTAssertEqual(deniedCall.client, "curl")

        let scopeDeniedCall = try XCTUnwrap(calls.first { $0.outcome == .denied && $0.detail?.contains("403") ?? false })
        XCTAssertEqual(scopeDeniedCall.kind, .search)
        XCTAssertEqual(scopeDeniedCall.query, "证据回链")

        let badCall = try XCTUnwrap(calls.first { $0.outcome == .failed && $0.detail?.contains("400") ?? false })
        XCTAssertNil(badCall.query)

        let notFoundCall = try XCTUnwrap(calls.first { $0.kind == .other && $0.outcome == .failed && $0.detail?.contains("404") ?? false })
        XCTAssertNil(notFoundCall.query)

        // query 截 200 字
        let longQuery = String(repeating: "证", count: 260)
        let longSearch = await service.handle(request("POST", "/v1/search", token: token.value, body: ["query": longQuery]))
        XCTAssertEqual(longSearch.status, 200)
        let recentLong = await rig.log.recent(limit: 1)
        let longCall = try XCTUnwrap(recentLong.first)
        XCTAssertEqual(longCall.query?.count, 200)

        // token 不落盘：整条记录序列化 + 全文件文本搜 token = 0 命中
        let encoder = JSONEncoder()
        let encoded = try encoder.encode(calls)
        XCTAssertFalse(String(data: encoded, encoding: .utf8)!.contains(token.value))
        let fileData = try await Data(contentsOf: rig.log.url)
        let fileText = String(data: fileData, encoding: .utf8) ?? ""
        XCTAssertFalse(fileText.contains(token.value))
        XCTAssertFalse(fileText.contains("Authorization"))
        XCTAssertFalse(fileText.contains("Bearer"))

        // health 也记一条
        _ = await service.handle(request("GET", "/v1/health"))
        let recentHealth = await rig.log.recent(limit: 1)
        let healthCall = try XCTUnwrap(recentHealth.first)
        XCTAssertEqual(healthCall.kind, .health)
        XCTAssertEqual(healthCall.outcome, .ok)
        XCTAssertEqual(healthCall.detail, "OK")
    }

    // MARK: - #26 CallLogStore 存储细节

    func testCallLogStoreSkipsBadLinesReloadsAndClears() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("mangoy-calls-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("service/calls.jsonl")
        let store = CallLogStore(url: url)

        let first = ServiceCall(at: TestRig.t0, client: "curl", kind: .search, query: "甲",
                                scope: "全部非归档画布", outcome: .ok, detail: "1 条命中", durationMS: 3)
        let second = ServiceCall(at: TestRig.t0.addingTimeInterval(5), client: "TestApp", kind: .ask, query: "乙",
                                 scope: "全部非归档画布", outcome: .refused, detail: "拒答 · 无命中", durationMS: 7)
        await store.append(first)
        await store.append(second)
        // 手动塞一行坏数据
        let handle = try FileHandle(forWritingTo: url)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data("{broken line\n".utf8))
        try handle.close()

        // 新实例（重启）能读回；坏行跳过
        let reloaded = CallLogStore(url: url)
        let calls = await reloaded.all()
        XCTAssertEqual(calls.map(\.id), [first.id, second.id])
        let skipped = await reloaded.lastSkippedLineCount
        XCTAssertEqual(skipped, 1)
        let recent = await reloaded.recent(limit: 50)
        XCTAssertEqual(recent.map(\.id), [second.id, first.id])
        let limited = await reloaded.recent(limit: 1)
        XCTAssertEqual(limited.map(\.id), [second.id])

        await reloaded.clear()
        let afterClear = await reloaded.all()
        XCTAssertTrue(afterClear.isEmpty)
        let recentAfterClear = await reloaded.recent(limit: 10)
        XCTAssertTrue(recentAfterClear.isEmpty)
    }

    // MARK: - #27 配置与端口

    func testServiceConfigRoundTripCorruptionAndPortValidation() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("mangoy-svccfg-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("service/config.json")
        let store = ServiceConfigStore(url: url)

        // 缺失文件 → 默认
        XCTAssertEqual(store.load(), ServiceConfig.default)
        XCTAssertEqual(ServiceConfig.default.port, 8787)
        XCTAssertEqual(ServiceConfig.default.readScope, .allActive)

        // 往返一致 + 新实例读回
        let tagID = TagID()
        let saved = ServiceConfig(port: 9090, readScope: .tags([tagID]))
        try store.save(saved)
        XCTAssertEqual(store.load(), saved)
        XCTAssertEqual(ServiceConfigStore(url: url).load(), saved)

        // 损坏 JSON → 默认值，不抛
        try Data("{ not a config".utf8).write(to: url)
        XCTAssertEqual(store.load(), ServiceConfig.default)

        // 端口校验：80 / 70000 被拒
        XCTAssertThrowsError(try store.save(ServiceConfig(port: 80))) { error in
            XCTAssertEqual(error as? ServiceConfigError, .invalidPort(80))
        }
        XCTAssertThrowsError(try ServiceConfig.validatedPort(70000)) { error in
            XCTAssertEqual(error as? ServiceConfigError, .invalidPort(70000))
        }
        XCTAssertThrowsError(try ServiceConfig.validatedPort(80))
        XCTAssertEqual(try ServiceConfig.validatedPort(1024), 1024)
        XCTAssertEqual(try ServiceConfig.validatedPort(65535), 65535)
        XCTAssertFalse(ServiceConfig.isValidPort(0))
        XCTAssertFalse(ServiceConfig.isValidPort(1023))
        XCTAssertTrue(ServiceConfig.isValidPort(1024))

        // 文件里端口越界 → 回默认端口，其余字段照常读回
        let encodedDefault = try JSONEncoder().encode(ServiceConfig(port: 8787, readScope: .allActive))
        let mutated = String(data: encodedDefault, encoding: .utf8)!
            .replacingOccurrences(of: "8787", with: "70000")
        try Data(mutated.utf8).write(to: url)
        XCTAssertEqual(store.load(), ServiceConfig.default)

        // 服务开关 / 写开关无持久化字段
        let encoded = String(data: try JSONEncoder().encode(ServiceConfig()), encoding: .utf8) ?? ""
        XCTAssertFalse(encoded.contains("allowWrite"))
        XCTAssertFalse(encoded.contains("enabled"))
        XCTAssertFalse(encoded.contains("running"))

        // 已删除标签 id 清理：保留有效、清掉无效；全清掉后为空（不退化成全部）
        let valid = TagID()
        let missing = TagID()
        let config = ServiceConfig(port: 8787, readScope: .tags([valid, missing]))
        let pruned = config.pruned(validTagIDs: [valid])
        XCTAssertEqual(pruned.removed, 1)
        XCTAssertEqual(pruned.config.readScope, .tags([valid]))
        let allGone = ServiceConfig(port: 8787, readScope: .tags([missing])).pruned(validTagIDs: [valid])
        XCTAssertEqual(allGone.removed, 1)
        XCTAssertEqual(allGone.config.readScope, .tags([]))
    }

    // MARK: - #26 client(from:) 三路 + token 生成

    func testClientParsingAndTokenGeneration() {
        XCTAssertEqual(ServiceCall.client(from: ["X-MangoY-Client": "TestApp", "User-Agent": "curl/8.4.0"]), "TestApp")
        XCTAssertEqual(ServiceCall.client(from: ["x-mangoy-client": "  My App  ", "User-Agent": "curl/8.4.0"]), "My App")
        XCTAssertEqual(ServiceCall.client(from: ["User-Agent": "curl/8.4.0"]), "curl")
        XCTAssertEqual(ServiceCall.client(from: ["User-Agent": "python-requests/2.32.0"]), "python-requests")
        XCTAssertEqual(ServiceCall.client(from: [:]), "未知应用")
        XCTAssertEqual(ServiceCall.client(from: ["X-MangoY-Client": "   ", "User-Agent": "curl/8.4.0"]), "curl")
        let longClient = String(repeating: "应", count: 80)
        XCTAssertEqual(ServiceCall.client(from: ["X-MangoY-Client": longClient]).count, 60)

        let token = ServiceToken.generate(now: TestRig.t0)
        XCTAssertEqual(token.value.count, 43)
        XCTAssertNil(token.value.rangeOfCharacter(from: CharacterSet(charactersIn: "+/=")))
        XCTAssertEqual(token.issuedAt, TestRig.t0)
        XCTAssertTrue(token.matches(token.value))
        XCTAssertFalse(token.matches("wrong"))
        XCTAssertFalse(token.matches(""))
        // 常量时间比较的边界：前缀 / 长度不同都算不等
        XCTAssertFalse(ServiceToken.constantTimeEquals("abc", "ab"))
        XCTAssertFalse(ServiceToken.constantTimeEquals("abc", "abd"))
        XCTAssertTrue(ServiceToken.constantTimeEquals("abc", "abc"))
        // 两次生成不同
        XCTAssertNotEqual(ServiceToken.generate().value, ServiceToken.generate().value)
    }
}
