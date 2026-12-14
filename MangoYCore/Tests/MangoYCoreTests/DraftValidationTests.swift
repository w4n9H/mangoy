import XCTest
@testable import MangoYCore

/// P2.3 的验收（docs/P2-functional-design.md §8）：合法 / 缺键 / 越界 / 自环 / 重复边 / 13 段 各一条，
/// 以及"修复请求只发一次"。**全纯函数 + 假修复器，零联网**。

// MARK: - JSON 拼装

private func sectionJSON(_ text: String, shape: String = "card", tint: String = "plain", role: String = "point") -> String {
    #"{"text":"\#(text)","shape":"\#(shape)","tint":"\#(tint)","role":"\#(role)"}"#
}

private func edgeJSON(_ from: Int, _ to: Int, _ label: String = "supports") -> String {
    #"{"from":\#(from),"to":\#(to),"label":"\#(label)"}"#
}

private func draftJSON(sections: [String],
                       relations: [String],
                       title: String = "并发要点",
                       tags: [String] = ["并发"]) -> String {
    let tagJSON = tags.map { "\"\($0)\"" }.joined(separator: ",")
    return """
    {"title":"\(title)","tags":[\(tagJSON)],"sections":[\(sections.joined(separator: ","))],"relations":[\(relations.joined(separator: ","))]}
    """
}

private func validDraft(sectionCount: Int = 6, relations: [String]? = nil) -> String {
    let sections = (0..<sectionCount).map { sectionJSON("第 \($0 + 1) 块正文") }
    let edges = relations ?? [edgeJSON(0, 1), edgeJSON(1, 2, "extends"), edgeJSON(2, 3, "contrasts")]
    return draftJSON(sections: sections, relations: edges)
}

/// 假修复器：记调用次数，按队列返回（用完重复最后一个），可注入失败。
private final class RepairSpy: @unchecked Sendable {
    private(set) var calls = 0
    private(set) var lastIssues: [DraftIssue] = []
    private(set) var lastJSON: String = ""
    private var replies: [String]
    private let failure: Error?
    private let onCall: (@Sendable () -> Void)?

    init(replies: [String] = [], failure: Error? = nil, onCall: (@Sendable () -> Void)? = nil) {
        self.replies = replies
        self.failure = failure
        self.onCall = onCall
    }

    func repair(_ json: String, _ issues: [DraftIssue]) async throws -> String {
        calls += 1
        lastJSON = json
        lastIssues = issues
        onCall?()
        if let failure { throw failure }
        guard !replies.isEmpty else { throw DeepSeekError.network("没有准备返回值") }
        return replies.count > 1 ? replies.removeFirst() : replies[0]
    }

    var assembler: DraftAssembler { DraftAssembler(repair: { try await self.repair($0, $1) }) }
}

private struct Boom: Error, LocalizedError {
    var errorDescription: String? { "修复请求超时" }
}

// MARK: - 校验

final class CanvasDraftValidatorTests: XCTestCase {

    func testAcceptsValidDraft() throws {
        let check = CanvasDraftValidator.validate(validDraft())
        XCTAssertTrue(check.isReady)
        XCTAssertTrue(check.issues.isEmpty)
        let draft = try XCTUnwrap(check.draft)
        XCTAssertEqual(draft.title, "并发要点")
        XCTAssertEqual(draft.tags, ["并发"])
        XCTAssertEqual(draft.sections.count, 6)
        let head = try XCTUnwrap(draft.sections.first)
        XCTAssertEqual(head.text, "第 1 块正文")
        XCTAssertEqual(head.shape, .card)
        XCTAssertEqual(head.tint, .plain)
        XCTAssertEqual(head.role, .point)
        XCTAssertEqual(draft.relations, [
            CanvasDraft.Edge(from: 0, to: 1, label: .supports),
            CanvasDraft.Edge(from: 1, to: 2, label: .extends),
            CanvasDraft.Edge(from: 2, to: 3, label: .contrasts),
        ])
    }

    func testKeepsShapeTintRoleFromModel() throws {
        let json = draftJSON(sections: [
            sectionJSON("总起", shape: "quote", tint: "sage", role: "lead"),
            sectionJSON("一", shape: "note", tint: "sand", role: "point"),
            sectionJSON("二", shape: "code", tint: "graphite", role: "citation"),
            sectionJSON("三", shape: "pill", tint: "rose", role: "claim"),
        ], relations: [edgeJSON(0, 1), edgeJSON(1, 2, "cites"), edgeJSON(2, 3, "contrasts")])
        let draft = try XCTUnwrap(CanvasDraftValidator.validate(json).draft)
        XCTAssertEqual(draft.sections.map(\.shape), [.quote, .note, .code, .pill])
        XCTAssertEqual(draft.sections.map(\.tint), [.sage, .sand, .graphite, .rose])
        XCTAssertEqual(draft.sections.map(\.role), [.lead, .point, .citation, .claim])
    }

    func testMissingKeyPointsAtTheExactPath() {
        var sections = (0..<6).map { sectionJSON("第 \($0 + 1) 块") }
        sections[1] = #"{"shape":"card","tint":"plain","role":"point"}"# // 少了 text
        let check = CanvasDraftValidator.validate(draftJSON(sections: sections,
                                                            relations: [edgeJSON(0, 1)]))
        XCTAssertFalse(check.isReady)
        XCTAssertTrue(check.issues.contains(.missingKey("sections[1].text")), "问题清单要给到键路径：\(check.issues)")
        XCTAssertTrue(check.issues.contains {
            if case .missingKey(let key) = $0 { return key == "sections[1].text" }
            return false
        })
    }

    func testWrongTypeIsReported() {
        let json = """
        {"title":123,"tags":["x"],"sections":[\(sectionJSON("a")),\(sectionJSON("b")),\(sectionJSON("c")),\(sectionJSON("d"))],"relations":[\(edgeJSON(0, 1)),\(edgeJSON(1, 2)),\(edgeJSON(2, 3))]}
        """
        let check = CanvasDraftValidator.validate(json)
        XCTAssertTrue(check.issues.contains(.wrongType(key: "title", expected: "字符串")), "\(check.issues)")
    }

    func testUnknownEnumValueListsWhatIsAllowed() {
        let json = validDraft(sectionCount: 4, relations: [edgeJSON(0, 1)])
            .replacingOccurrences(of: #""shape":"card""#, with: #""shape":"bubble""#)
        let check = CanvasDraftValidator.validate(json)
        guard case .unknownValue(let key, let got, let allowed)? = check.issues.first(where: {
            if case .unknownValue = $0 { return true }
            return false
        }) else {
            return XCTFail("应该报 unknownValue：\(check.issues)")
        }
        XCTAssertTrue(key.hasSuffix(".shape"))
        XCTAssertEqual(got, "bubble")
        XCTAssertTrue(allowed.contains("card") && allowed.contains("note"))
    }

    func testTooFewSections() {
        let check = CanvasDraftValidator.validate(draftJSON(sections: [sectionJSON("a"), sectionJSON("b"), sectionJSON("c")],
                                                            relations: [edgeJSON(0, 1)]))
        XCTAssertFalse(check.isReady)
        XCTAssertTrue(check.issues.contains(.tooFewSections(3)), "\(check.issues)")
    }

    func testRelationIndexOutOfRange() {
        let json = validDraft(sectionCount: 4, relations: [edgeJSON(0, 1), edgeJSON(3, 9)])
        let check = CanvasDraftValidator.validate(json)
        XCTAssertTrue(check.issues.contains(.relationOutOfRange(from: 3, to: 9, sectionCount: 4)), "\(check.issues)")
        XCTAssertEqual(check.draft?.relations.count, 1, "越界那条要丢掉，留下的那条仍然可用")
    }

    func testSelfLoopIsRejected() {
        let json = validDraft(sectionCount: 4, relations: [edgeJSON(0, 1), edgeJSON(2, 2, "extends")])
        let check = CanvasDraftValidator.validate(json)
        XCTAssertTrue(check.issues.contains(.relationSelfLoop(2)), "\(check.issues)")
    }

    func testDuplicateEdgeIsRejected() {
        let json = validDraft(sectionCount: 4, relations: [edgeJSON(0, 1), edgeJSON(0, 1, "cites")])
        let check = CanvasDraftValidator.validate(json)
        XCTAssertTrue(check.issues.contains(.relationDuplicate(from: 0, to: 1)), "\(check.issues)")
        XCTAssertEqual(check.draft?.relations.count, 1, "重复的只留第一条")
    }

    /// §4.2 第三条：13 段截到 12、多出的合并进最后一块、尾部标"（已合并 N 段）"。**这是本地修，不重问**。
    func testThirteenSectionsAreMergedLocallyWithoutRepair() throws {
        var sections = (0..<13).map { sectionJSON("第 \($0 + 1) 段") }
        sections[12] = sectionJSON("第十三段独有内容")
        let json = draftJSON(sections: sections,
                             relations: [edgeJSON(0, 1), edgeJSON(1, 2), edgeJSON(12, 0, "cites")])
        let check = CanvasDraftValidator.validate(json)
        XCTAssertTrue(check.isReady, "截断是本地可修，不该进修复：\(check.issues)")
        let draft = try XCTUnwrap(check.draft)
        XCTAssertEqual(draft.sections.count, 12)
        XCTAssertEqual(check.notes, [.mergedSections(1)])
        let tail = try XCTUnwrap(draft.sections.last)
        XCTAssertTrue(tail.text.contains("第十三段独有内容"), "多出的内容不能丢")
        XCTAssertTrue(tail.text.hasSuffix("（已合并 1 段）"))
        XCTAssertEqual(draft.relations.count, 3, "指向第 13 段的关系要改指合并后的最后一块")
        XCTAssertTrue(draft.relations.contains(CanvasDraft.Edge(from: 11, to: 0, label: .cites)))
    }

    /// schema 写死 "≥ 3（sections ≥ 4 时）"：1–2 条也要修一次，否则画布出来只有一条线。
    func testTooFewRelationsIsARepairIssue() {
        let json = validDraft(sectionCount: 6, relations: [edgeJSON(0, 1)])
        let check = CanvasDraftValidator.validate(json)
        XCTAssertFalse(check.isReady)
        XCTAssertEqual(check.issues, [.relationsTooFew(1)])
    }

    func testEmptyRelationsIsARepairIssue() {
        let json = validDraft(sectionCount: 6, relations: [])
        let check = CanvasDraftValidator.validate(json)
        XCTAssertFalse(check.isReady)
        XCTAssertEqual(check.issues, [.relationsEmpty])
        XCTAssertEqual(check.draft?.sections.count, 6, "段本身是好的，只是没关系")
    }

    /// "多一个键不算错，缺键算错"（§4.2 原文）。
    func testExtraKeysAreNotErrors() throws {
        let json = """
        {"title":"t","tags":["a"],"note":"多给的键","sections":[
          {"text":"a","shape":"card","tint":"plain","role":"point","weight":3},
          \(sectionJSON("b")),\(sectionJSON("c")),\(sectionJSON("d"))
        ],"relations":[\(edgeJSON(0, 1)),\(edgeJSON(1, 2)),\(edgeJSON(2, 3))]}
        """
        let check = CanvasDraftValidator.validate(json)
        XCTAssertTrue(check.issues.isEmpty, "\(check.issues)")
        XCTAssertEqual(try XCTUnwrap(check.draft).sections.count, 4)
    }

    func testCodeFencesAreStripped() throws {
        let check = CanvasDraftValidator.validate("```json\n" + validDraft() + "\n```")
        XCTAssertTrue(check.isReady, "\(check.issues)")
        XCTAssertEqual(try XCTUnwrap(check.draft).sections.count, 6)
    }

    func testGarbageJSONIsUnreadable() {
        let check = CanvasDraftValidator.validate("<html>gateway</html>")
        XCTAssertNil(check.draft)
        XCTAssertEqual(check.issues.count, 1)
        guard case .unreadableJSON = check.issues[0] else { return XCTFail("\(check.issues)") }
    }

    func testTitleAndTagsAreClampedLocally() throws {
        let longTitle = String(repeating: "标", count: 60)
        let json = draftJSON(sections: (0..<4).map { sectionJSON("第 \($0) 块") },
                             relations: [edgeJSON(0, 1), edgeJSON(1, 2), edgeJSON(2, 3)],
                             title: longTitle,
                             tags: ["一", "二", "三", "四", "五", "六"])
        let check = CanvasDraftValidator.validate(json)
        XCTAssertTrue(check.isReady, "标题/标签超限是本地可修：\(check.issues)")
        let draft = try XCTUnwrap(check.draft)
        XCTAssertEqual(draft.title.count, CanvasDraft.maxTitleChars)
        XCTAssertEqual(draft.tags.count, CanvasDraft.maxTags)
        XCTAssertTrue(check.notes.contains(.titleTruncated(from: 60)))
        XCTAssertTrue(check.notes.contains(.tagsTrimmed(dropped: 2)))
    }

    /// 单块超 200 字是**能改的问题** ⇒ 进修复清单让模型自己删；本地仍**不截**（截了就悄悄丢正文）。
    func testOverlongSectionIsAnIssueSoModelTrimsIt() throws {
        let long = String(repeating: "字", count: 300)
        let json = draftJSON(sections: [sectionJSON(long)] + (1..<4).map { sectionJSON("第 \($0) 块") },
                             relations: [edgeJSON(0, 1), edgeJSON(1, 2), edgeJSON(2, 3)])
        let check = CanvasDraftValidator.validate(json)
        XCTAssertFalse(check.isReady, "300 字该触发那一次修复")
        XCTAssertTrue(check.issues.contains(.sectionTooLong(index: 0, chars: 300)), "\(check.issues)")
        XCTAssertEqual(try XCTUnwrap(check.draft).sections.first?.text.count, 300, "不截，交给模型删")
    }

    /// 单块都不超也可能整体啰嗦（11 块 × 190 字 = 2090）：总量预算单独一档（2026-12-14 定）。
    func testBodyBudgetCatchesManyShortButBloatedBlocks() throws {
        let fat = String(repeating: "字", count: 190)
        let json = draftJSON(sections: (0..<11).map { _ in sectionJSON(fat) },
                             relations: [edgeJSON(0, 1), edgeJSON(1, 2), edgeJSON(2, 3)])
        let check = CanvasDraftValidator.validate(json)
        XCTAssertFalse(check.isReady)
        XCTAssertTrue(check.issues.contains(.bodyTooLong(chars: 2090, blocks: 11)), "\(check.issues)")
        XCTAssertFalse(check.issues.contains { if case .sectionTooLong = $0 { return true }; return false },
                       "单块 190 没超，别重复报")
    }

    /// 刚好卡线不算超（预算和单块都是「≤」）。
    func testBodyBudgetBoundaryIsInclusive() throws {
        let ok = String(repeating: "字", count: 200)
        let json = draftJSON(sections: (0..<10).map { _ in sectionJSON(ok) },
                             relations: [edgeJSON(0, 1), edgeJSON(1, 2), edgeJSON(2, 3)])
        let check = CanvasDraftValidator.validate(json)
        XCTAssertTrue(check.isReady, "10 块 × 200 = 2000 正好，别报：\(check.issues)")
    }
}

// MARK: - 一次修复

final class DraftAssemblerTests: XCTestCase {

    private let materials = [
        "第一段：并发不是并行，前者是结构、后者是硬件。",
        "第二段：actor 把状态关起来，跨 actor 只能发消息。",
        "第三段：Sendable 检查的是能不能跨隔离域传值。",
        "第四段：TaskGroup 适合扇出，Task 适合顺序等待。",
    ]

    func testValidDraftNeedsNoRepair() async {
        let spy = RepairSpy()
        let outcome = await spy.assembler.assemble(json: validDraft(), materials: materials)
        XCTAssertFalse(outcome.isFallback)
        XCTAssertEqual(outcome.draft.sections.count, 6)
        XCTAssertEqual(spy.calls, 0, "已经是好的就别花钱再问一次")
    }

    func testRepairsOnceThenAccepts() async {
        let broken = validDraft(sectionCount: 6, relations: [])
        let spy = RepairSpy(replies: [validDraft()])
        let outcome = await spy.assembler.assemble(json: broken, materials: materials)
        XCTAssertFalse(outcome.isFallback)
        XCTAssertEqual(spy.calls, 1)
        XCTAssertEqual(spy.lastIssues, [.relationsEmpty], "带回去的是整张清单，不是第一条")
        XCTAssertTrue(spy.lastJSON.contains("第 1 块正文"), "把上一版原样带回去，模型才知道要改什么")
        XCTAssertEqual(outcome.draft.sections.count, 6)
        XCTAssertEqual(outcome.draft.relations.count, 3)
    }

    func testRepairsOnlyOnceThenFallsBack() async {
        let stillBroken = validDraft(sectionCount: 3, relations: []) // 3 段：修不好
        let spy = RepairSpy(replies: [stillBroken])
        let outcome = await spy.assembler.assemble(json: stillBroken, materials: materials)
        XCTAssertTrue(outcome.isFallback, "修一次还不合格就降级，不许再问")
        XCTAssertEqual(spy.calls, 1, "修复请求只发一次（§4.2）")
        XCTAssertTrue(outcome.notes.contains { if case .fallbackUsed = $0 { return true }; return false })
        XCTAssertGreaterThanOrEqual(outcome.draft.sections.count, 4, "降级产物也要 4–6 块")
        XCTAssertEqual(outcome.draft.relations.count, 0, "降级不造假边")
    }

    func testRepairFailureFallsBackWithoutRetrying() async {
        let spy = RepairSpy(failure: Boom())
        let outcome = await spy.assembler.assemble(json: validDraft(sectionCount: 3, relations: [edgeJSON(0, 1)]),
                                                   materials: materials)
        XCTAssertTrue(outcome.isFallback)
        XCTAssertEqual(spy.calls, 1, "修复请求失败也不重发")
        XCTAssertTrue(outcome.notes.contains(.repairFailed("修复请求超时")))
    }

    /// §4.2 唯一的"修一次还空也接受"：关系空、别的都对 → 0 条边，不造假边。
    func testStillEmptyRelationsIsAcceptedAfterOneRepair() async {
        let noEdges = validDraft(sectionCount: 6, relations: [])
        let spy = RepairSpy(replies: [noEdges])
        let outcome = await spy.assembler.assemble(json: noEdges, materials: materials)
        XCTAssertFalse(outcome.isFallback)
        XCTAssertEqual(outcome.draft.relations.count, 0)
        XCTAssertTrue(outcome.notes.contains(.relationsDropped))
        XCTAssertEqual(spy.calls, 1)
    }

    /// 长度是**可接受**的问题：修一次还长就收下 + 灰字，不许因此降级成原文段落
    /// （降级会把整张画布换成素材原文，比"偏长"糟得多）。
    func testStillTooLongIsAcceptedAfterOneRepair() async {
        let fat = String(repeating: "字", count: 300)
        let bloated = draftJSON(sections: (0..<6).map { _ in sectionJSON(fat) },
                                relations: [edgeJSON(0, 1), edgeJSON(1, 2), edgeJSON(2, 3)])
        let spy = RepairSpy(replies: [bloated])
        let outcome = await spy.assembler.assemble(json: bloated, materials: materials)
        XCTAssertFalse(outcome.isFallback, "偏长不该降级")
        XCTAssertEqual(spy.calls, 1)
        XCTAssertEqual(outcome.draft.sections.count, 6)
        XCTAssertTrue(outcome.notes.contains { if case .textOverLimit = $0 { return true }; return false },
                      "偏长要留一条灰字：\(outcome.notes)")
    }

    func testRepairMessageListsEveryIssue() {
        let issues: [DraftIssue] = [
            .missingKey("sections[1].text"),
            .relationSelfLoop(2),
            .relationOutOfRange(from: 3, to: 9, sectionCount: 4),
        ]
        let message = DraftRepairPrompt.userMessage(issues: issues)
        for issue in issues {
            XCTAssertTrue(message.contains(issue.message), "清单漏了：\(issue)")
        }
        XCTAssertTrue(message.lowercased().contains("json"))
        XCTAssertLessThan(message.components(separatedBy: "\n").count, 12, "提示要短：别把 schema 再讲一遍")
    }
}

// MARK: - 降级产物

final class DraftFallbackTests: XCTestCase {

    func testSplitsParagraphsIntoFourToSixPlainBlocks() {
        let materials = [(0..<20).map { "第 \($0) 段原文，内容各不同。" }.joined(separator: "\n\n")]
        let draft = CanvasDraft.fallback(materials: materials)
        XCTAssertTrue((4...6).contains(draft.sections.count), "块数 \(draft.sections.count)")
        XCTAssertTrue(draft.relations.isEmpty)
        XCTAssertTrue(draft.sections.allSatisfy { $0.role == .point && $0.shape == .card })
        XCTAssertTrue(draft.title.hasPrefix("第 0 段"), "标题取第一段：\(draft.title)")
        // 内容不能丢：所有段落都还能找到
        let joined = draft.sections.map(\.text).joined(separator: "\n")
        for i in [0, 5, 12, 19] {
            XCTAssertTrue(joined.contains("第 \(i) 段原文"), "第 \(i) 段丢了")
        }
    }

    func testDoesNotFabricateBlocksWhenMaterialIsThin() {
        let draft = CanvasDraft.fallback(materials: ["只有一段话。"])
        XCTAssertEqual(draft.sections.count, 1, "一段素材就一块，不硬凑 4 块")
        XCTAssertEqual(draft.title, "只有一段话。")
    }

    func testNoMaterialStillProducesOneHonestBlock() {
        let draft = CanvasDraft.fallback(materials: ["", "   \n"])
        XCTAssertEqual(draft.sections.count, 1)
        XCTAssertEqual(draft.title, "整理结果")
        XCTAssertFalse(draft.sections.first?.text.isEmpty ?? true)
    }

    /// §4.2「不悄悄丢正文」：降级不提炼，所以它的切块粒度**归自己**（400 字），
    /// 不跟着模型产物那条 120 字走 —— 否则 5000 字素材会被切成 40 多块。
    func testLongMaterialIsSplitNotCutAtSectionLimit() {
        let huge = String(repeating: "长", count: 5000)
        let draft = CanvasDraft.fallback(materials: [huge])
        XCTAssertTrue(draft.sections.allSatisfy { $0.text.count <= CanvasDraft.fallbackSectionChars },
                      "有块超过 \(CanvasDraft.fallbackSectionChars) 字")
        XCTAssertEqual(draft.sections.map(\.text).joined().count, 5000, "降级不该丢正文")
        XCTAssertEqual(draft.sections.count, 13, "5000 / 400 = 12.5 → 13 块")
    }

    func testKeepsTitleAndTagsFromPartialDraft() {
        let draft = CanvasDraft.fallback(materials: ["一\n\n二\n\n三\n\n四"], title: "模型给的标题", tags: ["并发", "Swift"])
        XCTAssertEqual(draft.title, "模型给的标题")
        XCTAssertEqual(draft.tags, ["并发", "Swift"])
        XCTAssertEqual(draft.sections.count, 4)
    }
}
