import XCTest
@testable import MangoYCore

/// P2a §9 第 3、4、5、9 条：op 校验 / 别名 / 摘要 / 未知字段。
/// 纯函数，零磁盘零网络。
final class CanvasOpsTests: XCTestCase {

    // MARK: - 夹具

    struct Fixture {
        var snapshot: CanvasSnapshot
        var aliases: CanvasAliasTable
        var ids: [BlockID]
    }

    private func fixture(blockCount: Int = 9, chars: Int = 50, relations: Int = 3) -> Fixture {
        let canvasID = CanvasID()
        let ids = (0..<blockCount).map { _ in BlockID() }
        let aliases = CanvasAliasTable()
        aliases.seed(ids)
        let items = ids.enumerated().map { index, id in
            CanvasSnapshot.Item(id: id, kind: .text, title: "块\(index + 1)",
                                text: String(repeating: "字", count: chars),
                                frame: Frame(x: 0, y: CGFloat(index) * 140, width: 360, height: 120))
        }
        let labels: [RelationLabel] = [.supports, .extends, .contrasts, .cites]
        var edges: [Relation] = []
        for index in 0..<min(relations, max(blockCount - 1, 0)) {
            edges.append(Relation(canvasID: canvasID, from: ids[index], to: ids[index + 1], label: labels[index % labels.count]))
        }
        return Fixture(snapshot: CanvasSnapshot(canvasID: canvasID, title: "测试画布",
                                                size: Size(width: 2400, height: 1600),
                                                items: items, relations: edges),
                       aliases: aliases, ids: ids)
    }

    private func call(_ json: String) throws -> ToolCall {
        try ToolCallParser.parse(json)
    }

    private func failure(_ json: String, fixture: Fixture, deletedSoFar: Int = 0) -> ToolFailure? {
        do {
            _ = try CanvasOpValidator.validate(try call(json), snapshot: fixture.snapshot,
                                               aliases: fixture.aliases, deletedSoFar: deletedSoFar)
            return nil
        } catch let error as ToolFailure {
            return error
        } catch {
            return nil
        }
    }

    // MARK: - §9 第 3 条：8 种语义错误码各一条

    func testUnknownBlock() {
        let f = fixture()
        let out = failure(#"{"tool":"canvas","type":"get","block":"b99"}"#, fixture: f)
        XCTAssertEqual(out?.code, .unknownBlock)
        XCTAssertTrue(out?.message.contains("b99") ?? false)
    }

    func testInvalidEnum() {
        let f = fixture()
        let out = failure(#"{"tool":"canvas","type":"set_style","block":"b1","tint":"neon"}"#, fixture: f)
        XCTAssertEqual(out?.code, .invalidEnum)
        XCTAssertTrue(out?.hint?.contains("plain") ?? false, "要告诉模型合法值：\(out?.hint ?? "nil")")
    }

    func testTextTooLong() {
        let f = fixture()
        let text = String(repeating: "字", count: 300)
        let out = failure(#"{"tool":"canvas","type":"update_text","block":"b1","text":"\#(text)"}"#, fixture: f)
        XCTAssertEqual(out?.code, .textTooLong)
        XCTAssertTrue(out?.message.contains("200") ?? false)
    }

    func testBodyTooLong() {
        // 10 块 × 200 字 = 2000，已经顶满预算；再 add_block 就超
        let f = fixture(blockCount: 10, chars: 200, relations: 3)
        let text = String(repeating: "字", count: 200)
        let out = failure(#"{"tool":"canvas","type":"add_block","text":"\#(text)","source":null}"#, fixture: f)
        XCTAssertEqual(out?.code, .bodyTooLong)
        XCTAssertTrue(out?.message.contains("2200") ?? false, "\(out?.message ?? "nil")")
    }

    func testRelationDuplicate() {
        let f = fixture()
        // 夹具第一条就是 b1→b2 supports
        let out = failure(#"{"tool":"canvas","type":"add_relation","from":"b1","to":"b2","label":"supports"}"#, fixture: f)
        XCTAssertEqual(out?.code, .relationDuplicate)
    }

    func testRelationSelf() {
        let f = fixture()
        let out = failure(#"{"tool":"canvas","type":"add_relation","from":"b1","to":"b1","label":"supports"}"#, fixture: f)
        XCTAssertEqual(out?.code, .relationSelf)
    }

    func testBudgetExceededOnThirdDelete() {
        let f = fixture()
        let out = failure(#"{"tool":"canvas","type":"delete_block","block":"b1"}"#, fixture: f, deletedSoFar: 2)
        XCTAssertEqual(out?.code, .budgetExceeded)
        XCTAssertNil(failure(#"{"tool":"canvas","type":"delete_block","block":"b1"}"#, fixture: f, deletedSoFar: 1),
                     "第 2 块还允许删")
    }

    func testRemoveMissingRelation() {
        let f = fixture()
        let out = failure(#"{"tool":"canvas","type":"remove_relation","from":"b1","to":"b2","label":"contrasts"}"#, fixture: f)
        XCTAssertEqual(out?.code, .relationMissing)
    }

    // MARK: - §9 第 9 条：type / 必填 / 未知字段

    func testUnknownType() {
        let f = fixture()
        let out = failure(#"{"tool":"canvas","type":"teleport","block":"b1"}"#, fixture: f)
        XCTAssertEqual(out?.code, .unknownType)
    }

    func testMissingBlockField() {
        let f = fixture()
        let out = failure(#"{"tool":"canvas","type":"update_text","text":"新正文"}"#, fixture: f)
        XCTAssertEqual(out?.code, .missingField)
    }

    func testUpdateTextWithFrameIsUnknownField() {
        let f = fixture()
        let out = failure(#"{"tool":"canvas","type":"update_text","block":"b1","text":"改一下","frame":[10,20,300,100]}"#, fixture: f)
        XCTAssertEqual(out?.code, .unknownField)
        XCTAssertTrue(out?.hint?.contains("frame") ?? false, "要点名 frame 不给：\(out?.hint ?? "nil")")
    }

    func testAddBlockRequiresExplicitSource() {
        let f = fixture()
        let out = failure(#"{"tool":"canvas","type":"add_block","text":"新的一块"}"#, fixture: f)
        XCTAssertEqual(out?.code, .missingField)
        XCTAssertTrue(out?.message.contains("source") ?? false)
    }

    func testAddBlockRejectsGroupKind() {
        let f = fixture()
        let out = failure(#"{"tool":"canvas","type":"add_block","kind":"group","text":"x","source":null}"#, fixture: f)
        XCTAssertEqual(out?.code, .invalidEnum)
    }

    func testAddBlockAcceptsUrlOrPathOrNullSource() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("mangoy-op-ok-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("a.md")
        try Data("笔记".utf8).write(to: file)
        let gate = PathGate(roots: [root])
        let f = fixture()
        XCTAssertNotNil(try? CanvasOpValidator.validate(
            try call(#"{"tool":"canvas","type":"add_block","text":"x","source":{"url":"https://a.com"}}"#),
            snapshot: f.snapshot, aliases: f.aliases))
        XCTAssertNotNil(try? CanvasOpValidator.validate(
            try call(#"{"tool":"canvas","type":"add_block","text":"x","source":{"path":"\#(file.path)"}}"#),
            snapshot: f.snapshot, aliases: f.aliases, sourceGate: gate))
        XCTAssertNotNil(try? CanvasOpValidator.validate(
            try call(#"{"tool":"canvas","type":"add_block","text":"x","source":null}"#),
            snapshot: f.snapshot, aliases: f.aliases))
    }

    func testAddBlockPathSourceMustStayInsideGateRoots() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("mangoy-op-gate-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let inside = root.appendingPathComponent("note.md")
        try Data("笔记".utf8).write(to: inside)
        let f = fixture()
        let gate = PathGate(roots: [root])

        let ok = try call(#"{"tool":"canvas","type":"add_block","text":"x","source":{"path":"\#(inside.path)"}}"#)
        XCTAssertNotNil(try? CanvasOpValidator.validate(ok, snapshot: f.snapshot, aliases: f.aliases, sourceGate: gate))

        let outside = try call(#"{"tool":"canvas","type":"add_block","text":"x","source":{"path":"/etc/hosts"}}"#)
        XCTAssertThrowsError(try CanvasOpValidator.validate(outside, snapshot: f.snapshot, aliases: f.aliases,
                                                             sourceGate: gate)) { error in
            XCTAssertEqual((error as? ToolFailure)?.code, .outsideRoot)
        }
        let noGate = try call(#"{"tool":"canvas","type":"add_block","text":"x","source":{"path":"\#(inside.path)"}}"#)
        XCTAssertThrowsError(try CanvasOpValidator.validate(noGate, snapshot: f.snapshot, aliases: f.aliases)) { error in
            XCTAssertEqual((error as? ToolFailure)?.code, .outsideRoot, "没有授权根时路径来源一律拒，不默认放行")
        }
    }

    func testAddBlockRejectsInternalUrlSource() {
        let f = fixture()
        let out = failure(#"{"tool":"canvas","type":"add_block","text":"x","source":{"url":"http://127.0.0.1/admin"}}"#, fixture: f)
        XCTAssertEqual(out?.code, .outsideRoot)
        let bad = failure(#"{"tool":"canvas","type":"add_block","text":"x","source":{"url":"file:///etc/passwd"}}"#, fixture: f)
        XCTAssertNotNil(bad, "非 http(s) 的 scheme 也要在过闸时拒掉")
    }

    // MARK: - §9 第 4 条：别名映射

    func testAliasMapsToRealBlockID() throws {
        let f = fixture()
        let op = try CanvasOpValidator.validate(try call(#"{"tool":"canvas","type":"update_text","block":"b3","text":"短"}"#),
                                                snapshot: f.snapshot, aliases: f.aliases)
        guard case .updateText(let id, let text) = op else { return XCTFail("\(op)") }
        XCTAssertEqual(id, f.ids[2], "b3 要换成第 3 个块的真 id")
        XCTAssertEqual(text, "短")
    }

    func testAliasStaysStableAfterRemoval() {
        let f = fixture()
        let aliases = f.aliases
        aliases.remove(f.ids[1]) // 删 b2
        XCTAssertEqual(aliases.alias(for: f.ids[2]), "b3", "删了 b2 之后 b3 不能变成 b2")
        XCTAssertNil(aliases.id(for: "b2"), "被删的别名要失效")
    }

    func testNewBlockGetsNextAlias() {
        let f = fixture()
        let fresh = BlockID()
        XCTAssertEqual(f.aliases.register(fresh), "b10", "9 块之后新块是 b10")
    }

    // MARK: - done

    func testDoneToolAndCanvasDoneTypeBothWork() throws {
        let f = fixture()
        let direct = try CanvasOpValidator.validate(try call(#"{"tool":"done","summary":"改短了 b3"}"#),
                                                    snapshot: f.snapshot, aliases: f.aliases)
        guard case .done(let text) = direct else { return XCTFail("\(direct)") }
        XCTAssertEqual(text, "改短了 b3")

        let typed = try CanvasOpValidator.validate(try call(#"{"tool":"canvas","type":"done","summary":"合并了"}"#),
                                                   snapshot: f.snapshot, aliases: f.aliases)
        guard case .done(let second) = typed else { return XCTFail("\(typed)") }
        XCTAssertEqual(second, "合并了")
    }

    // MARK: - 解析层

    func testParserStripsFencesAndTrailingProse() throws {
        let raw = "```json\n{\"tool\":\"canvas\",\"type\":\"get\",\"block\":\"b1\"}\n```"
        XCTAssertEqual(try ToolCallParser.parse(raw).tool, .canvas)
        let chatty = "好，先看第一块：{\"tool\":\"done\",\"summary\":\"完毕\"} 就这样。"
        XCTAssertEqual(try ToolCallParser.parse(chatty)["summary"]?.stringValue, "完毕")
    }

    func testParserRejectsNonJSONWithNotJSON() {
        XCTAssertThrowsError(try ToolCallParser.parse("我先把 b3 改短")) { error in
            XCTAssertEqual((error as? ToolFailure)?.code, .notJSON)
        }
    }

    func testParserRejectsUnknownTool() {
        XCTAssertThrowsError(try ToolCallParser.parse(#"{"tool":"bash","command":"ls"}"#)) { error in
            XCTAssertEqual((error as? ToolFailure)?.code, .unknownTool)
        }
    }

    // MARK: - §9 第 5 条：摘要

    func testSummaryListsEveryBlockWithResolvableAlias() {
        let f = fixture(blockCount: 9, chars: 200, relations: 8)
        let summary = CanvasSummary.render(f.snapshot, aliases: f.aliases)

        for (index, id) in f.ids.enumerated() {
            let alias = "b\(index + 1)"
            XCTAssertTrue(summary.contains(alias), "摘要漏了 \(alias)")
            XCTAssertEqual(f.aliases.id(for: alias), id)
        }
        XCTAssertTrue(summary.contains("9 块"), summary)
        XCTAssertTrue(summary.contains("8 关系"), summary)
        XCTAssertLessThanOrEqual(summary.count, 1500, "摘要超了 1.5k token 的预算：\(summary.count) 字符")
    }

    func testSummaryNeverEmitsCoordinates() {
        let f = fixture()
        let summary = CanvasSummary.render(f.snapshot, aliases: f.aliases)
        XCTAssertFalse(summary.contains("360"), "块宽不能进摘要")
        XCTAssertFalse(summary.contains("140"), "块 y 不能进摘要")
        XCTAssertFalse(summary.contains("frame"), "不要提 frame")
    }

    func testSummaryShrinksPreviewWhenThereAreManyBlocks() {
        let f = fixture(blockCount: 20, chars: 200, relations: 3)
        let summary = CanvasSummary.render(f.snapshot, aliases: f.aliases)
        XCTAssertLessThanOrEqual(summary.count, 2000, "20 块也要压得住：\(summary.count)")
    }

    func testLongBlockPreviewIsTruncated() {
        let f = fixture(blockCount: 4, chars: 200, relations: 1)
        let summary = CanvasSummary.render(f.snapshot, aliases: f.aliases)
        XCTAssertTrue(summary.contains("…"), "预览要带省略号")
        XCTAssertFalse(summary.contains(String(repeating: "字", count: 80)), "预览不该带进去 80 个字")
    }
}
