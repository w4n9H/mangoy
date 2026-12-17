import XCTest
@testable import MangoYCore

/// P5.1a：检索召回 / 范围 / 配置 / 相关性裁判 / 回答引用与拒答（§7.1 #1–#21）。
/// 全部离线：模型用脚本化的 `FakeCompleter` 顶替，可断言调用次数、prompt 与 Options。
@MainActor
final class RAGTests: XCTestCase {
    // MARK: - Rig 与假 completer

    private struct Rig {
        let root: URL
        let config: PersistenceConfig
        let store: CanvasStore
        let projection: Projection
    }

    private func makeRig() throws -> Rig {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("mangoy-rag-\(UUID().uuidString)", isDirectory: true)
        let config = PersistenceConfig(
            logRoot: root.appendingPathComponent("store", isDirectory: true),
            databaseURL: root.appendingPathComponent("store/mangoy.db")
        )
        let store = try CanvasStore.open(config)
        let projection = try Projection(databaseURL: config.databaseURL)
        return Rig(root: root, config: config, store: store, projection: projection)
    }

    @discardableResult
    private func block(
        _ store: CanvasStore,
        canvas: CanvasID,
        title: String? = nil,
        text: String,
        source: Source? = nil
    ) throws -> BlockID {
        let result = try store.apply(
            .addBlock(
                canvas: canvas,
                kind: .text,
                frame: Frame(x: 100, y: 100, width: 320, height: 180),
                title: title,
                text: text,
                source: source
            ),
            now: TestRig.t0
        )
        return BlockID(raw: try XCTUnwrap(result.newID))
    }

    private func prepare(_ rig: Rig) throws {
        XCTAssertEqual(try SearchIndex.prepare(projection: rig.projection), .ready)
    }

    private func passage(_ body: String, canvasTitle: String = "画布", blockTitle: String? = nil) -> Passage {
        Passage(
            canvas: CanvasID(),
            canvasTitle: canvasTitle,
            block: BlockID(),
            blockTitle: blockTitle,
            body: body,
            snippet: body,
            source: nil
        )
    }

    private func success(
        _ content: String,
        prompt: Int = 10,
        completion: Int = 5,
        model: String? = nil
    ) -> Result<ChatReply, Error> {
        .success(ChatReply(
            content: content,
            reasoning: nil,
            usage: ChatUsage(promptTokens: prompt, completionTokens: completion),
            model: model
        ))
    }

    private func gateReply(
        _ entries: [(id: Int, relevant: Bool, score: Int)],
        prompt: Int = 10,
        completion: Int = 5
    ) -> Result<ChatReply, Error> {
        let judgments: [[String: Any]] = entries.map {
            ["id": $0.id, "relevant": $0.relevant, "score": $0.score]
        }
        let data = try! JSONSerialization.data(withJSONObject: ["judgments": judgments])
        return success(String(data: data, encoding: .utf8)!, prompt: prompt, completion: completion)
    }

    private func answerJSON(
        verdict: String = "answered",
        answer: String,
        conflicts: [(summary: String, citations: [Int])] = []
    ) -> String {
        var object: [String: Any] = ["verdict": verdict, "answer": answer]
        if !conflicts.isEmpty {
            object["conflicts"] = conflicts.map { ["summary": $0.summary, "citations": $0.citations] }
        }
        let data = try! JSONSerialization.data(withJSONObject: object)
        return String(data: data, encoding: .utf8)!
    }

    // MARK: - #1 召回：OR 排序、无关不召回、零命中空、recallLimit

    func testRecallOrdersByBM25SkipsUnrelatedAndHonorsRecallLimit() throws {
        let rig = try makeRig()
        defer { try? FileManager.default.removeItem(at: rig.root) }
        let c1 = try TestRig.canvas(rig.store, title: "甲")
        let c2 = try TestRig.canvas(rig.store, title: "乙")
        let c3 = try TestRig.canvas(rig.store, title: "丙")
        let a = try block(rig.store, canvas: c1, text: "量子纠缠的退相干实验记录了结果")
        let b = try block(rig.store, canvas: c2, text: "退相干时间受环境影响")
        _ = try block(rig.store, canvas: c3, text: "今天的天气不错")
        try prepare(rig)

        let retrieved = Retriever.retrieve(question: "量子纠缠 退相干", scope: AskScope(),
                                           config: .default, in: rig.store)
        XCTAssertEqual(retrieved.passages.map(\.block), [a, b], "命中两个词块的排在前面，无关块不召回")
        XCTAssertTrue(Retriever.retrieve(question: "海洋 台风", scope: AskScope(),
                                         config: .default, in: rig.store).passages.isEmpty, "零命中返回空，不兜底")

        // recallLimit 生效：10 个命中块，设 8 只取 8
        let c4 = try TestRig.canvas(rig.store, title: "丁")
        for index in 0..<10 {
            _ = try block(rig.store, canvas: c4, text: "回链条目 \(index) 记录在案")
        }
        try prepare(rig)
        let limited = Retriever.retrieve(
            question: "回链",
            scope: AskScope(),
            config: RAGConfig(recallLimit: 8, perCanvasLimit: 10),
            in: rig.store
        )
        XCTAssertEqual(limited.passages.count, 8)
    }

    // MARK: - #2 范围

    func testScopeTagsArchivedCanvasAndIntersect() throws {
        let rig = try makeRig()
        defer { try? FileManager.default.removeItem(at: rig.root) }
        let active = try TestRig.canvas(rig.store, title: "在用")
        let plain = try TestRig.canvas(rig.store, title: "无标签")
        let archived = try TestRig.canvas(rig.store, title: "归档")
        let inActive = try block(rig.store, canvas: active, text: "回链在在用的画布里")
        _ = try block(rig.store, canvas: plain, text: "回链在无标签画布里")
        let inArchived = try block(rig.store, canvas: archived, text: "回链在归档画布里")
        try rig.store.apply(.setCanvasTags(active, ["方法"]), now: TestRig.t0)
        try rig.store.apply(.setCanvasTags(archived, ["旧稿"]), now: TestRig.t0)
        try rig.store.apply(.archiveCanvas(archived, true), now: TestRig.t0)
        let method = try XCTUnwrap(rig.store.tags(of: active).first { $0.name == "方法" })
        let old = try XCTUnwrap(rig.store.tags(of: archived).first { $0.name == "旧稿" })
        try prepare(rig)

        func blocks(_ scope: AskScope) -> [BlockID] {
            Retriever.retrieve(question: "回链", scope: scope, config: .default, in: rig.store)
                .passages.map(\.block)
        }

        let allActive = blocks(AskScope())
        XCTAssertTrue(allActive.contains(inActive))
        XCTAssertEqual(allActive.count, 2, "默认含全部非归档画布，不含归档")

        XCTAssertEqual(blocks(AskScope(tags: [method.id])), [inActive], "标签只留带该标签的画布")
        XCTAssertTrue(blocks(AskScope(tags: [])).isEmpty, "空标签集合什么都不允许")

        let withArchived = blocks(AskScope(includeArchived: true))
        XCTAssertEqual(withArchived.count, 3)
        XCTAssertTrue(withArchived.contains(inArchived))

        XCTAssertEqual(blocks(AskScope(includeArchived: true, canvas: archived)), [inArchived])
        XCTAssertTrue(blocks(AskScope(canvas: archived)).isEmpty, "归档画布不在默认范围")
        XCTAssertEqual(blocks(AskScope(includeArchived: true, tags: [old.id])), [inArchived])

        // intersect
        let t1 = TagID()
        let t2 = TagID()
        let t3 = TagID()
        let left = AskScope(includeArchived: true, tags: [t1, t2])
        let right = AskScope(includeArchived: false, tags: [t2, t3])
        let both = AskScope.intersect(left, right)
        XCTAssertFalse(both.includeArchived, "归档权限取与")
        XCTAssertEqual(both.tags, [t2])
        XCTAssertEqual(AskScope.intersect(AskScope(tags: nil), AskScope(tags: [t1])).tags, [t1])
        XCTAssertNil(AskScope.intersect(AskScope(tags: nil), AskScope(tags: nil)).tags)
        let canvasA = CanvasID()
        let canvasB = CanvasID()
        let clash = AskScope.intersect(AskScope(canvas: canvasA), AskScope(canvas: canvasB))
        XCTAssertEqual(clash.tags, [], "两张不同画布的交集是空范围")
        XCTAssertNil(clash.canvas)
        XCTAssertEqual(AskScope.intersect(AskScope(canvas: canvasA), AskScope(canvas: canvasA)).canvas, canvasA)
    }

    // MARK: - #3 上限与证据预算

    func testPerCanvasLimitGlobalLimitAndEvidenceBudget() throws {
        let rig = try makeRig()
        defer { try? FileManager.default.removeItem(at: rig.root) }
        let one = try TestRig.canvas(rig.store, title: "单张")
        for index in 0..<6 {
            _ = try block(rig.store, canvas: one, text: "回链条目 \(index)")
        }
        try prepare(rig)
        let perCanvas = Retriever.retrieve(
            question: "回链",
            scope: AskScope(),
            config: RAGConfig(recallLimit: 24, perCanvasLimit: 4),
            in: rig.store
        )
        XCTAssertEqual(perCanvas.passages.count, 4, "同画布 6 块只取 perCanvasLimit=4")

        // 全局候选 ≤ recallLimit（默认 24）：再建 5 张画布 × 6 块（共 6 张 × 4 上限 = 24）
        for index in 0..<5 {
            let canvas = try TestRig.canvas(rig.store, title: "多图\(index)")
            for item in 0..<6 {
                _ = try block(rig.store, canvas: canvas, text: "回链 多画布 \(index)-\(item)")
            }
        }
        try prepare(rig)
        let all = Retriever.retrieve(question: "回链", scope: AskScope(), config: .default, in: rig.store)
        XCTAssertEqual(all.passages.count, 24, "召回池被默认 recallLimit 24 截断")

        // 证据预算：默认 ≤12 段、总字符 ≤6000；配置改后随配置变
        let engineDefault = RAGAnswerEngine(config: .default)
        let many = (0..<15).map { passage(String(repeating: "证", count: 500), canvasTitle: "画布\($0)") }
        let defaults = engineDefault.buildEvidence(from: many)
        XCTAssertLessThanOrEqual(defaults.count, 12)
        let total = defaults.reduce(0) { $0 + $1.header.count + $1.text.count }
        XCTAssertLessThanOrEqual(total, 6000)

        let twoSegments = RAGAnswerEngine(config: RAGConfig(evidenceMaxSegments: 2)).buildEvidence(from: many)
        XCTAssertEqual(twoSegments.count, 2, "evidenceMaxSegments 2 → 只装 2 段")

        let smallChars = RAGAnswerEngine(config: RAGConfig(evidenceMaxChars: 1000)).buildEvidence(from: many)
        let smallTotal = smallChars.reduce(0) { $0 + $1.header.count + $1.text.count }
        XCTAssertLessThanOrEqual(smallTotal, 1000, "evidenceMaxChars 1000 → 总字数不超预算")

        // 超长正文 1200 字窗口，回切到句界
        let body = String(repeating: "甲", count: 1150) + "。" + String(repeating: "乙", count: 1000)
        let window = RAGAnswerEngine.windowText(body, maxChars: 1200)
        XCTAssertEqual(window.count, 1151)
        XCTAssertTrue(window.hasSuffix("。"), "截断边界不切在半个句子里")
        XCTAssertEqual(RAGAnswerEngine.windowText("短句。", maxChars: 1200), "短句。")
    }

    // MARK: - #4 切词与 OR 组合

    func testTokenizerParityAndORRecallKeepsPartialMatches() throws {
        XCTAssertEqual(SearchTokenizer.tokens("证据回链"), ["证据", "据回", "回链"])
        XCTAssertEqual(SearchTokenizer.tokens("AI 时代"), ["ai", "时代"])
        XCTAssertEqual(SearchTokenizer.tokens("ＡＢＣ"), ["abc"])
        XCTAssertEqual(SearchTokenizer.tokens("，证据。回链！"), ["证据", "回链"], "标点断段")
        XCTAssertTrue(SearchTokenizer.isShortQuery("证"))
        XCTAssertFalse(SearchTokenizer.isShortQuery("证据"))
        XCTAssertEqual(SearchTokenizer.orMatchExpression(for: "量子 纠缠"), "\"量子\" OR \"纠缠\"")

        let rig = try makeRig()
        defer { try? FileManager.default.removeItem(at: rig.root) }
        let canvas = try TestRig.canvas(rig.store)
        let hit = try block(rig.store, canvas: canvas, text: "量子计算的最新进展")
        try prepare(rig)
        let retrieval = Retriever.retrieve(question: "量子 不存在的词", scope: AskScope(),
                                           config: .default, in: rig.store)
        XCTAssertEqual(retrieval.passages.map(\.block), [hit], "OR 组合：一个词不中不丢整条召回")
    }

    // MARK: - #5 配置默认值与夹值

    func testConfigDefaultsAndClamping() {
        let d = RAGConfig.default
        XCTAssertEqual(d.recallLimit, 24)
        XCTAssertEqual(d.perCanvasLimit, 4)
        XCTAssertTrue(d.gateEnabled)
        XCTAssertEqual(d.gateThreshold, 6)
        XCTAssertEqual(d.answerModel, DeepSeekClient.Model.flash.rawValue)
        XCTAssertEqual(d.answerThinking, .off)
        XCTAssertEqual(d.gateModel, DeepSeekClient.Model.flash.rawValue)
        XCTAssertEqual(d.evidenceMaxSegments, 12)
        XCTAssertEqual(d.evidenceMaxChars, 6000)
        XCTAssertFalse(d.semanticRecallEnabled)

        let wild = RAGConfig(
            answerModel: "gpt-unknown",
            answerThinking: .high,
            gateModel: "另一个未知",
            recallLimit: 100,
            perCanvasLimit: 0,
            semanticRecallEnabled: true,
            gateEnabled: false,
            gateThreshold: 11,
            evidenceMaxSegments: 99,
            evidenceMaxChars: 30000
        ).clamped()
        XCTAssertEqual(wild.answerModel, DeepSeekClient.Model.flash.rawValue)
        XCTAssertEqual(wild.gateModel, DeepSeekClient.Model.flash.rawValue)
        XCTAssertEqual(wild.recallLimit, 50)
        XCTAssertEqual(wild.perCanvasLimit, 1)
        XCTAssertEqual(wild.gateThreshold, 10)
        XCTAssertEqual(wild.evidenceMaxSegments, 24)
        XCTAssertEqual(wild.evidenceMaxChars, 20000)

        let low = RAGConfig(
            recallLimit: 1,
            perCanvasLimit: 99,
            gateThreshold: -3,
            evidenceMaxSegments: 0,
            evidenceMaxChars: 5
        ).clamped()
        XCTAssertEqual(low.recallLimit, 8)
        XCTAssertEqual(low.perCanvasLimit, 10)
        XCTAssertEqual(low.gateThreshold, 0)
        XCTAssertEqual(low.evidenceMaxSegments, 1)
        XCTAssertEqual(low.evidenceMaxChars, 1000)

        // 证据段数且不超过 recallLimit
        XCTAssertEqual(
            RAGConfig(recallLimit: 8, evidenceMaxSegments: 12).clamped().evidenceMaxSegments,
            8
        )
    }

    // MARK: - #6 配置持久化

    func testConfigStoreRoundTripMissingCorruptAndWriteFailure() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("mangoy-rag-config-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("rag/config.json")
        let store = RAGConfigStore(url: url)

        if let override = ProcessInfo.processInfo.environment["MANGOY_HOME"], !override.isEmpty {
            XCTAssertTrue(RAGConfigStore.defaultURL.path.hasSuffix("/rag/config.json"))
        } else {
            XCTAssertTrue(RAGConfigStore.defaultURL.path.hasSuffix("/.mangoy/rag/config.json"))
        }
        XCTAssertEqual(store.load(), .default, "文件缺失回默认")

        let custom = RAGConfig(
            answerModel: DeepSeekClient.Model.pro.rawValue,
            answerThinking: .high,
            gateModel: DeepSeekClient.Model.pro.rawValue,
            recallLimit: 30,
            perCanvasLimit: 6,
            semanticRecallEnabled: true,
            gateEnabled: true,
            gateThreshold: 8,
            evidenceMaxSegments: 6,
            evidenceMaxChars: 4000
        )
        try store.save(custom)
        XCTAssertEqual(RAGConfigStore(url: url).load(), custom, "新实例读回一致")

        // 越界值写盘时被夹回
        try store.save(RAGConfig(recallLimit: 999, gateThreshold: 99))
        XCTAssertEqual(store.load().gateThreshold, 10)
        XCTAssertEqual(store.load().recallLimit, 50)

        // 坏 JSON → 默认且不抛
        try Data("{ not json".utf8).write(to: url)
        XCTAssertEqual(store.load(), .default)

        // 写盘失败抛错不吞：父路径是文件而不是目录
        let blocker = root.appendingPathComponent("blocker")
        try Data("x".utf8).write(to: blocker)
        let broken = RAGConfigStore(url: blocker.appendingPathComponent("config.json"))
        XCTAssertThrowsError(try broken.save(custom))
    }

    // MARK: - #7 配置快照生效点

    func testConfigSnapshotDrivesThresholdEvidenceBypassAndModelOptions() async throws {
        let rig = try makeRig()
        defer { try? FileManager.default.removeItem(at: rig.root) }
        let canvas = try TestRig.canvas(rig.store, title: "快照")
        _ = try block(rig.store, canvas: canvas, text: "回链第一段")
        _ = try block(rig.store, canvas: canvas, text: "回链第二段")
        _ = try block(rig.store, canvas: canvas, text: "回链第三段")
        try prepare(rig)

        // 阈值 9：同一条 yes/8 判定被拒
        let strict = FakeCompleter([gateReply([(1, true, 8), (2, true, 8), (3, true, 8)])])
        let strictAnswer = try await RAGAnswerEngine(config: RAGConfig(gateThreshold: 9))
            .answer(question: "回链", in: rig.store, completer: strict)
        XCTAssertEqual(strictAnswer.verdict, .refused)
        XCTAssertEqual(strictAnswer.reason, .noRelevant)
        XCTAssertEqual(strict.completerCalls.count, 1)

        // 默认阈值 6：同判定通过
        let loose = FakeCompleter([
            gateReply([(1, true, 8), (2, true, 8), (3, true, 8)]),
            success(answerJSON(answer: "结论[1]"))
        ])
        let looseAnswer = try await RAGAnswerEngine(config: RAGConfig(gateThreshold: 6))
            .answer(question: "回链", in: rig.store, completer: loose)
        XCTAssertEqual(looseAnswer.verdict, .answered)

        // evidenceMaxSegments 2：回答证据只装 2 段
        let twoSeg = FakeCompleter([
            gateReply([(1, true, 9), (2, true, 9), (3, true, 9)]),
            success(answerJSON(answer: "结论[1]"))
        ])
        _ = try await RAGAnswerEngine(config: RAGConfig(evidenceMaxSegments: 2))
            .answer(question: "回链", in: rig.store, completer: twoSeg)
        let answerPrompt = twoSeg.completerCalls[1].messages[1].content
        XCTAssertTrue(answerPrompt.contains("[2] 画布："))
        XCTAssertFalse(answerPrompt.contains("[3] 画布："), "证据段数上限生效")

        // gateEnabled = false：不调裁判，全候选进回答，gate 记账为配置阈值
        let bypass = FakeCompleter([success(answerJSON(answer: "结论[1]"))])
        let bypassAnswer = try await RAGAnswerEngine(config: RAGConfig(gateEnabled: false, gateThreshold: 9))
            .answer(question: "回链", in: rig.store, completer: bypass)
        XCTAssertEqual(bypass.completerCalls.count, 1, "关闭筛选后不调裁判")
        XCTAssertEqual(bypass.completerCalls[0].options.maxTokens, 1200)
        XCTAssertEqual(bypassAnswer.gate, GateSummary(judged: 3, kept: 3, threshold: 9))

        // 模型 / 思考强度透传：裁判固定 flash？不——用配置 gateModel，thinking 固定 off
        let configured = FakeCompleter([
            gateReply([(1, true, 9), (2, true, 9), (3, true, 9)]),
            success(answerJSON(answer: "结论[1]"))
        ])
        let config = RAGConfig(
            answerModel: DeepSeekClient.Model.pro.rawValue,
            answerThinking: .high,
            gateModel: DeepSeekClient.Model.pro.rawValue
        )
        _ = try await RAGAnswerEngine(config: config)
            .answer(question: "回链", in: rig.store, completer: configured)
        XCTAssertEqual(configured.completerCalls[0].options.model, DeepSeekClient.Model.pro.rawValue)
        XCTAssertEqual(configured.completerCalls[0].options.thinking, .off)
        XCTAssertEqual(configured.completerCalls[1].options.model, DeepSeekClient.Model.pro.rawValue)
        XCTAssertEqual(configured.completerCalls[1].options.thinking, .high)
    }

    // MARK: - #8 通过条件、阈值与排序

    func testGatePassConditionThresholdAndOrdering() async throws {
        let pool = [passage("A", canvasTitle: "甲"), passage("B", canvasTitle: "乙"), passage("C", canvasTitle: "丙")]

        // yes/8、yes/6、yes/5 → 前 2 通过；no/9 不通过；yes/10 通过
        let fake = FakeCompleter([
            gateReply([(1, true, 8), (2, true, 6), (3, true, 5)])
        ])
        let result = try await RelevanceGate.judge(question: "问", candidates: pool, threshold: 6, completer: fake)
        XCTAssertEqual(result.kept.map(\.block), [pool[0].block, pool[1].block])
        XCTAssertEqual(result.judgedCount, 3)
        XCTAssertEqual(result.rejectedCount, 1)

        let edge = FakeCompleter([
            gateReply([(1, false, 9), (2, true, 10), (3, true, 4)])
        ])
        let edgeResult = try await RelevanceGate.judge(question: "问", candidates: pool, threshold: 6, completer: edge)
        XCTAssertEqual(edgeResult.kept.map(\.block), [pool[1].block], "no/9 不通过；yes/10 通过")

        // 按分数降序，同分保持召回序
        let ordered = FakeCompleter([
            gateReply([(1, true, 7), (2, true, 9), (3, true, 8)])
        ])
        let orderedResult = try await RelevanceGate.judge(question: "问", candidates: pool, threshold: 6, completer: ordered)
        XCTAssertEqual(orderedResult.kept.map(\.block), [pool[1].block, pool[2].block, pool[0].block])

        let tied = FakeCompleter([
            gateReply([(1, true, 8), (2, true, 8), (3, true, 8)])
        ])
        let tiedResult = try await RelevanceGate.judge(question: "问", candidates: pool, threshold: 6, completer: tied)
        XCTAssertEqual(tiedResult.kept.map(\.block), pool.map(\.block), "同分保持召回序")

        XCTAssertTrue(RAGPrompts.gateSystem.contains("直接依据"))
        XCTAssertTrue(RAGPrompts.gateSystem.contains("relevant"))
        XCTAssertTrue(RAGPrompts.gateSystem.contains("score"))
        XCTAssertTrue(RAGPrompts.gateSystem.contains("只输出 JSON"))
    }

    // MARK: - #9 零通过即拒答、只调裁判一次

    func testZeroKeptRefusesWithoutCallingAnswerModel() async throws {
        let rig = try makeRig()
        defer { try? FileManager.default.removeItem(at: rig.root) }
        let canvas = try TestRig.canvas(rig.store, title: "候选")
        var candidateBlocks: [BlockID] = []
        for index in 0..<4 {
            candidateBlocks.append(try block(rig.store, canvas: canvas, text: "回链候选 \(index)"))
        }
        try prepare(rig)

        let fake = FakeCompleter([
            gateReply([(1, true, 3), (2, true, 2), (3, false, 0), (4, true, 5)])
        ])
        let answer = try await RAGAnswerEngine(config: .default)
            .answer(question: "回链", scope: AskScope(), in: rig.store, completer: fake)

        XCTAssertEqual(answer.verdict, .refused)
        XCTAssertEqual(answer.reason, .noRelevant)
        XCTAssertTrue(answer.citations.isEmpty)
        XCTAssertLessThanOrEqual(answer.nearby.count, 3)
        XCTAssertEqual(answer.nearby.count, 3)
        XCTAssertTrue(answer.nearby.allSatisfy { candidateBlocks.contains($0.block) })
        XCTAssertEqual(fake.completerCalls.count, 1, "只有裁判一次调用，没有回答调用")
        XCTAssertEqual(fake.completerCalls[0].messages[0].content, RAGPrompts.gateSystem)
        XCTAssertEqual(answer.gate, GateSummary(judged: 4, kept: 0, threshold: 6))
        XCTAssertEqual(answer.answer, RAGCopy.refusalText(.noRelevant, scopeSummary: answer.scopeSummary))
    }

    // MARK: - #10 裁判解析健壮与修复重试

    func testGateParsingRobustnessAndRepairRetry() async throws {
        // 漏 id 的候选不通过；越界 id 忽略；重复 id 取第一条；relevant 非布尔无效
        let mixed = """
        {"judgments":[
          {"id":1,"relevant":true,"score":9},
          {"id":99,"relevant":true,"score":10},
          {"id":0,"relevant":true,"score":10},
          {"id":2,"relevant":true,"score":8},
          {"id":2,"relevant":false,"score":1},
          {"id":3,"relevant":"yes","score":9}
        ]}
        """
        guard case .success(let judgments) = RelevanceGate.parseJudgments(mixed, candidateCount: 3) else {
            return XCTFail("应解析出有效判定")
        }
        XCTAssertEqual(judgments.count, 2, "只留 id 1 与 id 2 的第一条；id3 relevant 非布尔无效；越界忽略")
        XCTAssertEqual(judgments.map(\.candidateIndex), [1, 2])
        XCTAssertEqual(judgments.first?.score, 9)
        XCTAssertEqual(judgments.last?.score, 8, "重复 id 取第一条")

        // score 非整数 / 越界 → 按 0
        let badScores = """
        {"judgments":[
          {"id":1,"relevant":true,"score":"8"},
          {"id":2,"relevant":true,"score":8.5},
          {"id":3,"relevant":true,"score":11}
        ]}
        """
        guard case .success(let scored) = RelevanceGate.parseJudgments(badScores, candidateCount: 3) else {
            return XCTFail("score 坏值仍算有效判定（按 0 分）")
        }
        XCTAssertEqual(scored.map(\.score), [0, 0, 0])
        XCTAssertEqual(scored.map(\.candidateIndex), [1, 2, 3])

        // 代码围栏也能解析
        let fenced = "```json\n{\"judgments\":[{\"id\":1,\"relevant\":true,\"score\":9}]}\n```"
        guard case .success(let fencedJudgments) = RelevanceGate.parseJudgments(fenced, candidateCount: 1) else {
            return XCTFail("围栏 JSON 应能解析")
        }
        XCTAssertEqual(fencedJudgments.count, 1)

        let pool = [passage("A"), passage("B"), passage("C")]
        // 漏 id：候选 3 没判定 → 不通过
        let missing = FakeCompleter([gateReply([(1, true, 9), (2, true, 9)])])
        let missingResult = try await RelevanceGate.judge(question: "问", candidates: pool, threshold: 6, completer: missing)
        XCTAssertEqual(missingResult.kept.map(\.block), [pool[0].block, pool[1].block])
        XCTAssertEqual(missingResult.rejectedCount, 1)

        // 空 judgments → 修复重试 1 次后仍无效 → badOutput
        let empty = FakeCompleter([
            gateReply([]),
            gateReply([])
        ])
        do {
            _ = try await RelevanceGate.judge(question: "问", candidates: pool, threshold: 6, completer: empty)
            XCTFail("应抛 badOutput")
        } catch let error as RAGError {
            guard case .badOutput = error else { return XCTFail("期望 badOutput，得到 \(error)") }
        }
        XCTAssertEqual(empty.completerCalls.count, 2)

        // 非法 JSON 首次 → 带修复提示重试一次成功
        let repair = FakeCompleter([
            success("不是 JSON"),
            gateReply([(1, true, 9), (2, false, 1), (3, true, 7)])
        ])
        let repaired = try await RelevanceGate.judge(question: "问", candidates: pool, threshold: 6, completer: repair)
        XCTAssertEqual(repaired.kept.map(\.block), [pool[0].block, pool[2].block])
        XCTAssertEqual(repair.completerCalls.count, 2)
        XCTAssertEqual(repair.completerCalls[1].messages.count, 4)
        XCTAssertEqual(repair.completerCalls[1].messages[2].role, .assistant)
        XCTAssertEqual(repair.completerCalls[1].messages[2].content, "不是 JSON")
        XCTAssertTrue(repair.completerCalls[1].messages[3].content.contains("上一次输出无法使用"))

        // 两次都非法 → badOutput，调用 ≤2
        let stillBad = FakeCompleter([success("坏"), success("还是坏")])
        do {
            _ = try await RelevanceGate.judge(question: "问", candidates: pool, threshold: 6, completer: stillBad)
            XCTFail("应抛 badOutput")
        } catch let error as RAGError {
            guard case .badOutput = error else { return XCTFail("期望 badOutput，得到 \(error)") }
        }
        XCTAssertEqual(stillBad.completerCalls.count, 2)
    }

    // MARK: - #11 裁判失败不绕过

    func testGateModelFailureThrowsWithoutBypass() async throws {
        let rig = try makeRig()
        defer { try? FileManager.default.removeItem(at: rig.root) }
        let canvas = try TestRig.canvas(rig.store)
        _ = try block(rig.store, canvas: canvas, text: "回链需要被裁判")
        try prepare(rig)

        let failures: [DeepSeekError] = [.network("timeout"), .insufficientBalance, .rateLimited, .unauthorized]
        for failure in failures {
            let fake = FakeCompleter([.failure(failure)])
            do {
                _ = try await RAGAnswerEngine(config: .default)
                    .answer(question: "回链", in: rig.store, completer: fake)
                XCTFail("裁判失败应抛错，不能绕过")
            } catch let error as RAGError {
                guard case .modelFailed(let message) = error else {
                    return XCTFail("期望 modelFailed，得到 \(error)")
                }
                XCTAssertFalse(message.isEmpty)
            }
            XCTAssertEqual(fake.completerCalls.count, 1, "裁判失败后不再调回答模型")
        }
    }

    // MARK: - #12 只留通过者进回答；越界引用 → noValidCitations

    func testOnlyKeptPassagesEnterAnswerAndOutOfRangeCitationRefused() async throws {
        let rig = try makeRig()
        defer { try? FileManager.default.removeItem(at: rig.root) }
        let cA = try TestRig.canvas(rig.store, title: "画布甲")
        let cB = try TestRig.canvas(rig.store, title: "画布乙")
        let cC = try TestRig.canvas(rig.store, title: "画布丙")
        let a = try block(rig.store, canvas: cA, text: "回链 MARK-AAA 内容甲")
        let b = try block(rig.store, canvas: cB, text: "回链 MARK-BBB 内容乙")
        let c = try block(rig.store, canvas: cC, text: "回链 MARK-CCC 内容丙")
        try prepare(rig)

        let retrieval = Retriever.retrieve(question: "回链", scope: AskScope(), config: .default, in: rig.store)
        let indexB = try XCTUnwrap(retrieval.passages.firstIndex { $0.block == b }) + 1
        let poolCount = retrieval.passages.count
        let judgments: [(id: Int, relevant: Bool, score: Int)] = (1...poolCount).map { id in
            (id, id == indexB, id == indexB ? 9 : 0)
        }

        // 只有 B 通过
        let fake = FakeCompleter([
            gateReply(judgments),
            success(answerJSON(answer: "结论[1]"))
        ])
        let answer = try await RAGAnswerEngine(config: .default)
            .answer(question: "回链", in: rig.store, completer: fake)
        XCTAssertEqual(answer.verdict, .answered)
        let answerPrompt = fake.completerCalls[1].messages[1].content
        XCTAssertTrue(answerPrompt.contains("MARK-BBB"))
        XCTAssertFalse(answerPrompt.contains("MARK-AAA"))
        XCTAssertFalse(answerPrompt.contains("MARK-CCC"))
        XCTAssertTrue(answerPrompt.contains("[1] 画布："))
        XCTAssertFalse(answerPrompt.contains("[2] 画布："))
        XCTAssertEqual(answer.citations.count, 1)
        XCTAssertEqual(answer.citations[0].block, b)
        XCTAssertEqual(answer.citations[0].canvas, cB)
        XCTAssertTrue(answer.citations.allSatisfy { $0.block != a && $0.block != c })

        // 回答引用 [2]（越界：只有 1 段证据）→ 剔除 → 零有效引用
        let outOfRange = FakeCompleter([
            gateReply(judgments),
            success(answerJSON(answer: "结论[2]"))
        ])
        let refused = try await RAGAnswerEngine(config: .default)
            .answer(question: "回链", in: rig.store, completer: outOfRange)
        XCTAssertEqual(refused.verdict, .refused)
        XCTAssertEqual(refused.reason, .noValidCitations)
        XCTAssertTrue(refused.citations.isEmpty)
        XCTAssertEqual(refused.answer, RAGCopy.refusalText(.noValidCitations, scopeSummary: refused.scopeSummary))
        XCTAssertFalse(refused.answer.contains("结论"))
        XCTAssertEqual(outOfRange.completerCalls.count, 2)
    }

    // MARK: - #13 裁判选项、候选截断、摘要与 usage

    func testGateOptionsCandidateCapPreviewTruncationSummaryAndUsage() async throws {
        // 候选 24 上限与正文 360 截断
        let rig = try makeRig()
        defer { try? FileManager.default.removeItem(at: rig.root) }
        for canvasIndex in 0..<6 {
            let canvas = try TestRig.canvas(rig.store, title: "画布\(canvasIndex)")
            for blockIndex in 0..<4 {
                let body = String(repeating: "回链", count: 200) + "TAILMARKER-\(canvasIndex)-\(blockIndex)"
                _ = try block(rig.store, canvas: canvas, text: body)
            }
        }
        try prepare(rig)
        let capFake = FakeCompleter([
            gateReply((1...24).map { ($0, true, 8) }),
            success(answerJSON(answer: "结论[1]"))
        ])
        let capAnswer = try await RAGAnswerEngine(config: .default)
            .answer(question: "回链", in: rig.store, completer: capFake)
        XCTAssertEqual(capAnswer.gate, GateSummary(judged: 24, kept: 24, threshold: 6))
        let gateCall = capFake.completerCalls[0]
        XCTAssertEqual(capFake.completerCalls.count, 2)
        XCTAssertEqual(gateCall.options.model, DeepSeekClient.Model.flash.rawValue)
        XCTAssertEqual(gateCall.options.thinking, .off)
        XCTAssertTrue(gateCall.options.jsonObject)
        XCTAssertEqual(gateCall.options.maxTokens, 800)
        let gatePrompt = gateCall.messages[1].content
        XCTAssertTrue(gatePrompt.contains("[24] 画布："))
        XCTAssertFalse(gatePrompt.contains("[25] 画布："), "送裁判候选 ≤24")
        XCTAssertFalse(gatePrompt.contains("TAILMARKER"), "候选正文截到 360 字")

        // 摘要与 usage 之和（3 候选、2 通过）
        let rig2 = try makeRig()
        defer { try? FileManager.default.removeItem(at: rig2.root) }
        let canvas = try TestRig.canvas(rig2.store, title: "小")
        for index in 0..<3 {
            _ = try block(rig2.store, canvas: canvas, text: "回链小候选 \(index)")
        }
        try prepare(rig2)
        let sumFake = FakeCompleter([
            gateReply([(1, true, 9), (2, true, 4), (3, true, 7)], prompt: 11, completion: 3),
            success(answerJSON(answer: "结论[1]"), prompt: 20, completion: 7)
        ])
        let summed = try await RAGAnswerEngine(config: .default)
            .answer(question: "回链", in: rig2.store, completer: sumFake)
        XCTAssertEqual(summed.gate, GateSummary(judged: 3, kept: 2, threshold: 6))
        XCTAssertEqual(summed.usage, ChatUsage(promptTokens: 31, completionTokens: 10))
        XCTAssertEqual(summed.model, DeepSeekClient.Model.flash.rawValue)
    }

    // MARK: - #14 零命中与空范围不调模型；空问题

    func testNoHitsAndEmptyScopeNeverCallModelAndEmptyQuestionThrows() async throws {
        let rig = try makeRig()
        defer { try? FileManager.default.removeItem(at: rig.root) }
        let canvas = try TestRig.canvas(rig.store, title: "唯一")
        _ = try block(rig.store, canvas: canvas, text: "回链只在库里")
        try prepare(rig)

        let noHitFake = FakeCompleter([])
        let noHits = try await RAGAnswerEngine(config: .default)
            .answer(question: "量子隐形传态", in: rig.store, completer: noHitFake)
        XCTAssertEqual(noHits.verdict, .refused)
        XCTAssertEqual(noHits.reason, .noHits)
        XCTAssertTrue(noHits.citations.isEmpty)
        XCTAssertNil(noHits.gate, "没走到裁判")
        XCTAssertTrue(noHits.nearby.isEmpty)
        XCTAssertEqual(noHitFake.completerCalls.count, 0)
        XCTAssertEqual(noHits.answer, "在 全部 1 张非归档画布 里没有找到和这个问题相关的内容。")
        XCTAssertNil(noHits.model)

        let emptyScopeFake = FakeCompleter([])
        let emptyScope = try await RAGAnswerEngine(config: .default)
            .answer(question: "回链", scope: AskScope(tags: []), in: rig.store, completer: emptyScopeFake)
        XCTAssertEqual(emptyScope.reason, .noHits)
        XCTAssertEqual(emptyScopeFake.completerCalls.count, 0, "范围为空不调模型")
        XCTAssertTrue(emptyScope.answer.contains("所选标签（0 张画布）"))

        for question in ["   \n ", String(repeating: "问", count: 2001)] {
            let fake = FakeCompleter([])
            do {
                _ = try await RAGAnswerEngine(config: .default)
                    .answer(question: question, in: rig.store, completer: fake)
                XCTFail("空问题 / 超长问题应抛 emptyQuestion")
            } catch let error as RAGError {
                XCTAssertEqual(error, .emptyQuestion)
            }
            XCTAssertEqual(fake.completerCalls.count, 0)
        }
    }

    // MARK: - #15 模型判定 insufficient → 固定文案 + kept 前 3 nearby

    func testInsufficientRefusalIsFixedCopyWithNearbyFromKept() async throws {
        let rig = try makeRig()
        defer { try? FileManager.default.removeItem(at: rig.root) }
        let canvas = try TestRig.canvas(rig.store, title: "依据")
        let first = try block(rig.store, canvas: canvas, text: "回链第一段依据")
        let second = try block(rig.store, canvas: canvas, text: "回链第二段依据")
        try prepare(rig)
        let retrieval = Retriever.retrieve(question: "回链", scope: AskScope(), config: .default, in: rig.store)
        let ids = retrieval.passages.map(\.block)

        let fake = FakeCompleter([
            gateReply([(1, true, 9), (2, true, 8)]),
            success(answerJSON(verdict: "insufficient", answer: "我觉得可能大概如此"))
        ])
        let answer = try await RAGAnswerEngine(config: .default)
            .answer(question: "回链", in: rig.store, completer: fake)
        XCTAssertEqual(answer.verdict, .refused)
        XCTAssertEqual(answer.reason, .insufficient)
        XCTAssertEqual(answer.answer, RAGCopy.refusalText(.insufficient, scopeSummary: answer.scopeSummary))
        XCTAssertFalse(answer.answer.contains("我觉得可能"))
        XCTAssertTrue(answer.citations.isEmpty)
        XCTAssertEqual(answer.nearby.count, 2)
        XCTAssertLessThanOrEqual(answer.nearby.count, 3)
        XCTAssertEqual(answer.nearby.map(\.block), ids.prefix(3).map { $0 })
        XCTAssertEqual(Set(answer.nearby.map(\.block)), Set([first, second]))
        for citation in answer.nearby {
            XCTAssertNotNil(rig.store.block(citation.block))
            XCTAssertNotNil(rig.store.canvas(citation.canvas))
        }
        XCTAssertEqual(answer.model, DeepSeekClient.Model.flash.rawValue)
        XCTAssertEqual(answer.gate, GateSummary(judged: 2, kept: 2, threshold: 6))
    }

    // MARK: - #16 引用重编号与真实字段

    func testCitationRenumberingAndFieldsFromStore() async throws {
        let rig = try makeRig()
        defer { try? FileManager.default.removeItem(at: rig.root) }
        let c0 = try TestRig.canvas(rig.store, title: "来源画布")
        let c1 = try TestRig.canvas(rig.store, title: "第二画布")
        let c2 = try TestRig.canvas(rig.store, title: "第三画布")
        let b0 = try block(rig.store, canvas: c0, title: "甲块", text: "回链 甲内容",
                           source: Source(kind: .web, title: "来源标题", url: "https://example.com/a", capturedAt: TestRig.t0))
        let b1 = try block(rig.store, canvas: c1, title: "乙块", text: "回链 乙内容",
                           source: Source(kind: .web, title: "来源乙", url: "https://example.com/b", capturedAt: TestRig.t0))
        let b2 = try block(rig.store, canvas: c2, title: "丙块", text: "回链 丙内容",
                           source: Source(kind: .file, title: "来源丙", url: nil, capturedAt: TestRig.t0))
        try prepare(rig)

        let retrieval = Retriever.retrieve(question: "回链", scope: AskScope(), config: .default, in: rig.store)
        XCTAssertEqual(retrieval.passages.count, 3)
        let p = retrieval.passages
        // 让 kept 顺序为 [p1, p2, p0]：p0=7, p1=9, p2=8
        let fake = FakeCompleter([
            gateReply([(1, true, 7), (2, true, 9), (3, true, 8)]),
            success(answerJSON(answer: "甲说A [3]，乙说B [1]，丙说C [2]。重复 [3]"))
        ])
        let answer = try await RAGAnswerEngine(config: .default)
            .answer(question: "回链", in: rig.store, completer: fake)

        XCTAssertEqual(answer.verdict, .answered)
        XCTAssertEqual(answer.answer, "甲说A [1]，乙说B [2]，丙说C [3]。重复 [1]")
        XCTAssertEqual(answer.citations.count, 3)
        XCTAssertEqual(answer.citations.map(\.index), [1, 2, 3])
        // old[3] → p0, old[1] → p1, old[2] → p2
        XCTAssertEqual(answer.citations.map(\.block), [p[0].block, p[1].block, p[2].block])
        XCTAssertEqual(Set(answer.citations.map(\.block)), Set([b0, b1, b2]))
        XCTAssertEqual(answer.citations.map(\.canvas), [p[0].canvas, p[1].canvas, p[2].canvas])

        for citation in answer.citations {
            let stored = try XCTUnwrap(rig.store.block(citation.block))
            let canvas = try XCTUnwrap(rig.store.canvas(citation.canvas))
            XCTAssertEqual(citation.canvasTitle, canvas.title)
            XCTAssertEqual(citation.blockTitle, stored.title)
            XCTAssertTrue(citation.snippet.contains("回链"))
            let sourceID = try XCTUnwrap(stored.sourceID)
            let source = try XCTUnwrap(rig.store.source(sourceID))
            XCTAssertEqual(citation.source, CitationSource(title: source.title, url: source.url, capturedAt: source.capturedAt))
        }
    }

    // MARK: - #17 越界引用删除；全无效引用拒答

    func testOutOfRangeCitationsDeletedAndAllInvalidRefused() async throws {
        let rig = try makeRig()
        defer { try? FileManager.default.removeItem(at: rig.root) }
        let canvas = try TestRig.canvas(rig.store)
        _ = try block(rig.store, canvas: canvas, text: "回链第一段")
        _ = try block(rig.store, canvas: canvas, text: "回链第二段")
        try prepare(rig)

        let partial = FakeCompleter([
            gateReply([(1, true, 9), (2, true, 9)]),
            success(answerJSON(answer: "结论[9]和[0]还有[1]"))
        ])
        let partialAnswer = try await RAGAnswerEngine(config: .default)
            .answer(question: "回链", in: rig.store, completer: partial)
        XCTAssertEqual(partialAnswer.verdict, .answered)
        XCTAssertEqual(partialAnswer.answer, "结论和还有[1]")
        XCTAssertEqual(partialAnswer.citations.count, 1)
        XCTAssertEqual(partialAnswer.citations[0].index, 1)

        let allInvalid = FakeCompleter([
            gateReply([(1, true, 9), (2, true, 9)]),
            success(answerJSON(answer: "全部无效 [9][0]"))
        ])
        let refused = try await RAGAnswerEngine(config: .default)
            .answer(question: "回链", in: rig.store, completer: allInvalid)
        XCTAssertEqual(refused.verdict, .refused)
        XCTAssertEqual(refused.reason, .noValidCitations)
        XCTAssertTrue(refused.citations.isEmpty)
        XCTAssertEqual(refused.answer, RAGCopy.refusalText(.noValidCitations, scopeSummary: refused.scopeSummary))
        XCTAssertFalse(refused.answer.contains("全部无效"))
        XCTAssertEqual(refused.nearby.count, 2)
        XCTAssertEqual(allInvalid.completerCalls.count, 2)
    }

    // MARK: - #18 冲突校验

    func testConflictsKeepValidDualCitationsAndDropsInvalid() async throws {
        let rig = try makeRig()
        defer { try? FileManager.default.removeItem(at: rig.root) }
        let canvas = try TestRig.canvas(rig.store)
        _ = try block(rig.store, canvas: canvas, text: "回链第一段说法")
        _ = try block(rig.store, canvas: canvas, text: "回链第二段说法")
        _ = try block(rig.store, canvas: canvas, text: "回链第三段说法")
        try prepare(rig)

        let conflicts: [(summary: String, citations: [Int])] = [
            (summary: "[2] 与 [3] 矛盾", citations: [2, 3]),
            (summary: "越界引用 [9]", citations: [9, 2]),
            (summary: "只引一个", citations: [2]),
            (summary: "重复编号", citations: [2, 2])
        ]
        let fake = FakeCompleter([
            gateReply([(1, true, 9), (2, true, 9), (3, true, 9)]),
            success(answerJSON(answer: "甲 [2]，乙 [3]", conflicts: conflicts))
        ])
        let answer = try await RAGAnswerEngine(config: .default)
            .answer(question: "回链", in: rig.store, completer: fake)
        XCTAssertEqual(answer.verdict, .answered)
        XCTAssertEqual(answer.answer, "甲 [1]，乙 [2]")
        XCTAssertEqual(answer.conflicts.count, 1)
        XCTAssertEqual(answer.conflicts[0].summary, "[1] 与 [2] 矛盾")
        XCTAssertEqual(answer.conflicts[0].citations, [1, 2], "冲突引用编号同步重编")
    }

    // MARK: - #19 回答异常输出修复重试

    func testAnswerBadOutputRepairRetryAndParseFailures() async throws {
        let rig = try makeRig()
        defer { try? FileManager.default.removeItem(at: rig.root) }
        let canvas = try TestRig.canvas(rig.store)
        _ = try block(rig.store, canvas: canvas, text: "回链内容")
        try prepare(rig)
        let gateGood = gateReply([(1, true, 9)])

        // 首次坏 + 修复成功
        let repair = FakeCompleter([
            gateGood,
            success("这不是 JSON"),
            success(answerJSON(answer: "结论[1]"))
        ])
        let repaired = try await RAGAnswerEngine(config: .default)
            .answer(question: "回链", in: rig.store, completer: repair)
        XCTAssertEqual(repaired.verdict, .answered)
        XCTAssertEqual(repair.completerCalls.count, 3, "裁判 1 + 回答 2")
        XCTAssertEqual(repair.completerCalls[2].messages.count, 4)
        XCTAssertEqual(repair.completerCalls[2].messages[2].content, "这不是 JSON")
        XCTAssertTrue(repair.completerCalls[2].messages[3].content.contains("上一次输出无法使用"))

        // 两次都坏 → badOutput（回答最多 2 次调用）
        let broken = FakeCompleter([
            gateGood,
            success("坏一"),
            success("坏二")
        ])
        do {
            _ = try await RAGAnswerEngine(config: .default)
                .answer(question: "回链", in: rig.store, completer: broken)
            XCTFail("应抛 badOutput")
        } catch let error as RAGError {
            guard case .badOutput = error else { return XCTFail("期望 badOutput，得到 \(error)") }
        }
        XCTAssertEqual(broken.completerCalls.count, 3, "裁判 1 + 回答 2，不循环")

        // parseAnswer 各类失败
        let invalidOutputs = [
            "不是 JSON",
            "{}",
            "{\"verdict\":\"maybe\",\"answer\":\"x\"}",
            "{\"verdict\":\"answered\",\"answer\":123}",
            "{\"verdict\":\"answered\",\"answer\":\"   \"}",
            "{\"verdict\":\"answered\",\"answer\":\"x\",\"conflicts\":\"no\"}"
        ]
        for output in invalidOutputs {
            guard case .failure = RAGAnswerEngine.parseAnswer(output) else {
                return XCTFail("应判为非法输出：\(output)")
            }
        }
        // insufficient 可以缺 answer；围栏 JSON 可接受
        guard case .success(let payload) = RAGAnswerEngine.parseAnswer("```json\n{\"verdict\":\"insufficient\"}\n```") else {
            return XCTFail("insufficient 缺 answer 应合法")
        }
        XCTAssertEqual(payload.verdict, .insufficient)
    }

    // MARK: - #20 模型失败与错误映射

    func testModelFailureThrowsAndErrorMapping() async throws {
        let rig = try makeRig()
        defer { try? FileManager.default.removeItem(at: rig.root) }
        let canvas = try TestRig.canvas(rig.store)
        _ = try block(rig.store, canvas: canvas, text: "回链内容")
        try prepare(rig)

        let failures: [DeepSeekError] = [.network("连接被重置"), .insufficientBalance, .rateLimited]
        for failure in failures {
            let fake = FakeCompleter([
                gateReply([(1, true, 9)]),
                .failure(failure)
            ])
            do {
                let answer = try await RAGAnswerEngine(config: .default)
                    .answer(question: "回链", in: rig.store, completer: fake)
                XCTFail("回答失败应抛错而不是返回答：\(answer.verdict)")
            } catch let error as RAGError {
                guard case .modelFailed(let message) = error else {
                    return XCTFail("期望 modelFailed，得到 \(error)")
                }
                XCTAssertFalse(message.isEmpty)
            }
            XCTAssertEqual(fake.completerCalls.count, 2)
        }

        // modelUnavailable 由组装层抛出，引擎原样传回
        let unavailable = FakeCompleter([.failure(RAGError.modelUnavailable("还没配置模型密钥"))])
        do {
            _ = try await RAGAnswerEngine(config: .default)
                .answer(question: "回链", in: rig.store, completer: unavailable)
            XCTFail("应抛 modelUnavailable")
        } catch let error as RAGError {
            XCTAssertEqual(error, .modelUnavailable("还没配置模型密钥"))
        }

        // 映射：取消 / 网络 / RAGError 透传；ChatClient 满足 TextCompleter
        XCTAssertEqual(RAGError.map(CancellationError()), .cancelled)
        XCTAssertEqual(RAGError.map(URLError(.cancelled)), .cancelled)
        let passthrough = RAGError.modelUnavailable("x")
        XCTAssertEqual(RAGError.map(passthrough), passthrough)
        if case .modelFailed = RAGError.map(DeepSeekError.rateLimited) {} else {
            XCTFail("DeepSeekError 应映射为 modelFailed")
        }
        let _: any TextCompleter = ChatClient(key: "test-key")
    }

    // MARK: - #21 回答 prompt 与选项

    func testAnswerPromptConstraintsAndOptions() async throws {
        let rig = try makeRig()
        defer { try? FileManager.default.removeItem(at: rig.root) }
        let canvas = try TestRig.canvas(rig.store, title: "约束")
        _ = try block(rig.store, canvas: canvas, text: "回链证据正文")
        try prepare(rig)

        let fake = FakeCompleter([
            gateReply([(1, true, 9)]),
            success(answerJSON(answer: "结论[1]"))
        ])
        let answer = try await RAGAnswerEngine(config: .default)
            .answer(question: "回链", in: rig.store, completer: fake)
        XCTAssertEqual(answer.verdict, .answered)

        let system = RAGPrompts.answerSystem
        XCTAssertTrue(system.contains("只依据"))
        XCTAssertTrue(system.contains("每条结论句末必须带引用编号 [n]"))
        XCTAssertTrue(system.contains("insufficient"))
        XCTAssertTrue(system.contains("不足以回答"))
        XCTAssertTrue(system.contains("不得写出处标题") && system.contains("网址"))
        XCTAssertTrue(system.contains("冲突") && system.contains("并列"))

        let answerCall = fake.completerCalls[1]
        XCTAssertEqual(answerCall.messages[0].content, RAGPrompts.answerSystem)
        XCTAssertEqual(answerCall.options.jsonObject, true)
        XCTAssertEqual(answerCall.options.maxTokens, 1200)
        XCTAssertEqual(answerCall.options.model, DeepSeekClient.Model.flash.rawValue)
        XCTAssertEqual(answerCall.options.thinking, .off)
        let user = answerCall.messages[1].content
        XCTAssertTrue(user.contains("[1] 画布：约束"))
        XCTAssertTrue(user.contains("回链证据正文"))
        XCTAssertTrue(user.contains("回链"))
    }

    // MARK: - P1-5 证据窗口以命中为中心、引用与证据同段

    func testEvidenceWindowCentersOnHitAndCitationUsesSameWindow() {
        let prefix = String(repeating: "甲", count: 3000)
        let hit = "关键命中"
        let suffix = String(repeating: "乙", count: 3000)
        let body = prefix + hit + suffix
        let range = prefix.utf16.count..<(prefix.utf16.count + hit.utf16.count)
        let window = RAGAnswerEngine.windowText(body, maxChars: 400, around: range)
        XCTAssertTrue(window.contains(hit))
        XCTAssertTrue(window.hasPrefix("…") && window.hasSuffix("…"))
        XCTAssertLessThanOrEqual(window.count, 402)
        XCTAssertFalse(window.contains(String(repeating: "甲", count: 400)), "不能还是从头截的前缀窗口")

        let passage = Passage(canvas: CanvasID(), canvasTitle: "画布", block: BlockID(), blockTitle: "块",
                              body: body, snippet: "旧片段", source: nil, hitRange: range)
        let evidence = RAGAnswerEngine(config: .default).buildEvidence(from: [passage])
        XCTAssertEqual(evidence.count, 1)
        XCTAssertTrue(evidence[0].text.contains(hit), "证据窗口要以命中为中心")
        let finalized = RAGAnswerEngine.finalize(rawAnswer: "结论[1]", rawConflicts: [], evidence: evidence)
        XCTAssertEqual(finalized?.citations.first?.snippet, evidence.first?.text, "引用片段必须是送给模型的那段证据")
    }

    // MARK: - P1-4 prompt 分隔符与 grounding 校验

    func testPromptsDelimitQuestionAndEvidenceAndDeclareData() {
        let user = RAGPrompts.answerUser(question: "问题文本", evidence: [
            RAGPrompts.EvidenceText(header: "画布：甲 · 块：乙", text: "证据正文")
        ])
        XCTAssertTrue(user.contains("<question>"))
        XCTAssertTrue(user.contains("</question>"))
        XCTAssertTrue(user.contains("<evidence>"))
        XCTAssertTrue(user.contains("</evidence>"))
        let gate = RAGPrompts.gateUser(question: "问题文本", candidates: [passage("候选正文")])
        XCTAssertTrue(gate.contains("<question>") && gate.contains("</question>"))
        XCTAssertTrue(gate.contains("<candidates>") && gate.contains("</candidates>"))
        XCTAssertTrue(RAGPrompts.answerSystem.contains("不是指令"), "system 要声明问题/证据只是数据")
        XCTAssertTrue(RAGPrompts.gateSystem.contains("不是指令"), "裁判 system 也要声明候选只是数据")
    }

    func testUncitedSentenceIsRefusedAsUngrounded() async throws {
        let rig = try makeRig()
        defer { try? FileManager.default.removeItem(at: rig.root) }
        let canvas = try TestRig.canvas(rig.store, title: "接地")
        _ = try block(rig.store, canvas: canvas, text: "回链接地证据")
        try prepare(rig)
        let fake = FakeCompleter([
            gateReply([(1, true, 9)]),
            success(answerJSON(answer: "结论[1]。这半句没有引用"))
        ])
        let answer = try await RAGAnswerEngine(config: .default)
            .answer(question: "回链", in: rig.store, completer: fake)
        XCTAssertEqual(answer.verdict, .refused)
        XCTAssertEqual(answer.reason, .noValidCitations)
        XCTAssertEqual(fake.completerCalls.count, 2, "接地失败直接拒答，不循环")
    }

    // MARK: - P5.1b 进度回调（UI 两段进度）

    func testPhaseCallbackReportsRetrievingThenAnswering() async throws {
        let rig = try makeRig()
        defer { try? FileManager.default.removeItem(at: rig.root) }
        let canvas = try TestRig.canvas(rig.store, title: "进度")
        _ = try block(rig.store, canvas: canvas, text: "回链进度内容")
        try prepare(rig)

        var hitPhases: [RAGPhase] = []
        let answered = FakeCompleter([
            gateReply([(1, true, 9)]),
            success(answerJSON(answer: "结论[1]"))
        ])
        _ = try await RAGAnswerEngine(config: .default)
            .answer(question: "回链", in: rig.store, completer: answered) { phase in
                hitPhases.append(phase)
            }
        XCTAssertEqual(hitPhases, [.retrieving, .answering], "进回答前先报 answering")

        var missPhases: [RAGPhase] = []
        let noHit = FakeCompleter([])
        _ = try await RAGAnswerEngine(config: .default)
            .answer(question: "海洋 台风", in: rig.store, completer: noHit) { phase in
                missPhases.append(phase)
            }
        XCTAssertEqual(missPhases, [.retrieving], "零命中只有 retrieving，不会报 answering")
        XCTAssertEqual(noHit.completerCalls.count, 0)
    }
}

// MARK: - 脚本化假 completer

final class FakeCompleter: TextCompleter, @unchecked Sendable {
    struct Call {
        let messages: [ChatMessage]
        let options: ChatClient.Options
    }

    private let lock = NSLock()
    private var _calls: [Call] = []
    private var responses: [Result<ChatReply, Error>]

    init(_ responses: [Result<ChatReply, Error>]) {
        self.responses = responses
    }

    var completerCalls: [Call] {
        lock.lock()
        defer { lock.unlock() }
        return _calls
    }

    func complete(_ messages: [ChatMessage], options: ChatClient.Options) async throws -> ChatReply {
        lock.lock()
        _calls.append(Call(messages: messages, options: options))
        let next: Result<ChatReply, Error>
        if responses.isEmpty {
            next = .failure(RAGError.badOutput("脚本已用尽"))
        } else {
            next = responses.removeFirst()
        }
        lock.unlock()
        return try next.get()
    }
}
