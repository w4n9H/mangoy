import XCTest
@testable import MangoYCore

/// P2.4 的验收（§8）：确定性、无重叠、界内、缩列宽不缩字号；「一轮一条 ChangeSet」。
private func section(_ text: String, role: DraftRole = .point,
                     shape: BlockShape = .card, tint: BlockTint = .plain) -> CanvasDraft.Section {
    CanvasDraft.Section(text: text, shape: shape, tint: tint, role: role)
}

private func draft(_ count: Int, lead: Bool = true) -> CanvasDraft {
    var sections = (0..<count).map { section("第 \($0 + 1) 块正文，讲一件独立的事。") }
    if lead, count > 2 {
        sections[0] = section("# 总起\n一句话结论。", role: .lead)
        sections[count - 1] = section("来源：example.com", role: .citation)
        sections[count - 2] = section("结论：先结构后内容。", role: .claim)
    }
    return CanvasDraft(title: "测试画布", tags: ["测试"], sections: sections, relations: [
        CanvasDraft.Edge(from: 0, to: 1, label: .supports),
        CanvasDraft.Edge(from: 1, to: 2, label: .extends),
    ])
}

final class CanvasLayoutPackerTests: XCTestCase {

    private let canvas = Size(CanvasDefaults.size)

    func testSameInputTwiceIsIdentical() {
        let sections = draft(8).sections
        let a = CanvasLayoutPacker.pack(sections: sections, canvas: canvas)
        let b = CanvasLayoutPacker.pack(sections: sections, canvas: canvas)
        XCTAssertEqual(a, b, "同一输入两次排版必须一模一样（不许掺随机/时间）")
    }

    func testColumnCountFollowsSectionCount() {
        XCTAssertEqual(CanvasLayoutPacker.columnCount(for: 4), 1)
        XCTAssertEqual(CanvasLayoutPacker.columnCount(for: 5), 2)
        XCTAssertEqual(CanvasLayoutPacker.columnCount(for: 8), 2)
        XCTAssertEqual(CanvasLayoutPacker.columnCount(for: 9), 3)
        XCTAssertEqual(CanvasLayoutPacker.columnCount(for: 12), 3)
        XCTAssertEqual(CanvasLayoutPacker.columnCount(for: 13), 4)
        XCTAssertEqual(CanvasLayoutPacker.columnCount(for: 17), 5)
        XCTAssertEqual(CanvasLayoutPacker.columnCount(for: 20), 5)
        XCTAssertEqual(CanvasLayoutPacker.columnCount(for: 24), 6, "最多 6 列")
    }

    /// 20 块复杂画布：排版能摊开，不溢出、不重叠。
    func testTwentyBlocksFitWithoutOverlap() {
        let sections = draft(20).sections
        let result = CanvasLayoutPacker.pack(sections: sections, canvas: canvas)
        XCTAssertFalse(result.overflowed, "20 块在标准画布 6 列内该放得下")
        for i in result.frames.indices {
            XCTAssertTrue(result.frames[i].isInside(canvasSize: canvas), "第 \(i) 块出界: \(result.frames[i])")
            for j in result.frames.indices where j > i {
                XCTAssertFalse(result.frames[i].cgRect.intersects(result.frames[j].cgRect),
                               "第 \(i) 与第 \(j) 块重叠")
            }
        }
    }

    /// 内容多到标准画布装不下：`DraftComposer.plan` 把画布撑大（封顶 maxSize），不把块夹重叠。
    func testDenseDraftGrowsCanvasInsteadOfOverflowing() {
        let long = String(repeating: "字", count: 400)
        let sections = (0..<20).map { _ in section(long) }
        let dense = CanvasDraft(title: "内容很多", sections: sections, relations: [])
        let plan = DraftComposer.plan(dense, sources: [])
        XCTAssertGreaterThan(plan.size.height, CanvasDefaults.size.height, "该把画布撑高")
        XCTAssertLessThanOrEqual(plan.size.width, CanvasDefaults.maxSize.width)
        XCTAssertLessThanOrEqual(plan.size.height, CanvasDefaults.maxSize.height)
        XCTAssertFalse(plan.layout.overflowed, "撑大之后不该溢出")
        for frame in plan.layout.frames {
            XCTAssertTrue(frame.isInside(canvasSize: plan.size), "块出界: \(frame) in \(plan.size)")
        }
    }

    func testLeadSpansAllColumnsAndSitsFirst() throws {
        let result = CanvasLayoutPacker.pack(sections: draft(6).sections, canvas: canvas)
        XCTAssertEqual(result.columns, 2)
        let leadIndex = try XCTUnwrap(result.order.first)
        let lead = result.frames[leadIndex]
        XCTAssertEqual(lead.width, 340 * 2 + 40, "lead 跨列：宽 = 列数×340 + 列距")
        XCTAssertEqual(lead.x, CanvasLayoutPacker.margin)
        XCTAssertEqual(lead.y, CanvasLayoutPacker.margin)
        // 其它块都在 lead 下面
        for (index, frame) in result.frames.enumerated() where index != leadIndex {
            XCTAssertGreaterThanOrEqual(frame.y, lead.maxY, "块 \(index) 压到 lead 上了")
        }
    }

    /// 模型经常漏给 `lead`（P2.5 真机：7 块全是 point/claim，右列顶上留了个大洞）。
    /// "第一块跨列"的口径必须与配色一致 —— 都按**排版序第一块**，不看模型给的 role。
    func testFirstBlockSpansEvenWhenModelForgetsLeadRole() throws {
        var sections = (0..<6).map { section("第 \($0 + 1) 块正文。") }
        sections[0] = section("# 总起\n一句话结论。", role: .point)  // 不是 .lead
        let result = CanvasLayoutPacker.pack(sections: sections, canvas: canvas)
        let first = try XCTUnwrap(result.order.first)
        XCTAssertEqual(result.frames[first].width, 340 * 2 + 40, "第一块必须跨列，否则右列顶上留空洞")
        // 没有块再从顶边起：每一列的起点都在第一块下面
        let below = result.frames[first].maxY
        for (index, frame) in result.frames.enumerated() where index != first {
            XCTAssertGreaterThanOrEqual(frame.y, below, "块 \(index) 的 y 在第一块之内")
        }
    }

    func testColumnsAreBalancedWithinOne() {
        let result = CanvasLayoutPacker.pack(sections: draft(8).sections, canvas: canvas)
        let rest = result.frames.enumerated().filter { $0.offset != result.order.first }
        let left = rest.filter { $0.element.x == CanvasLayoutPacker.margin }.count
        let right = rest.count - left
        XCTAssertLessThanOrEqual(abs(left - right), 1, "两列 \(left)/\(right) 差超过 1")
    }

    func testNoOverlapAndInsideCanvas() {
        for count in [4, 6, 8, 10, 12] {
            let sections = draft(count).sections
            let result = CanvasLayoutPacker.pack(sections: sections, canvas: canvas)
            XCTAssertFalse(result.overflowed, "\(count) 块不该溢出：\(result.frames.map(\.maxY).max() ?? 0)")

            for (index, frame) in result.frames.enumerated() {
                XCTAssertTrue(frame.isInside(canvasSize: canvas), "第 \(index) 块出界: \(frame)")
                XCTAssertTrue(frame.meetsMinimumSize, "第 \(index) 块小于最小尺寸: \(frame)")
            }
            for i in result.frames.indices {
                for j in result.frames.indices where j > i {
                    XCTAssertFalse(result.frames[i].cgRect.intersects(result.frames[j].cgRect),
                                   "\(count) 块：第 \(i) 与第 \(j) 块重叠")
                }
            }
        }
    }

    func testCitationAndClaimGoLast() {
        let result = CanvasLayoutPacker.pack(sections: draft(6).sections, canvas: canvas)
        let roles = result.order.map { draft(6).sections[$0].role }
        XCTAssertEqual(roles.first, .lead, "lead 必须第一个")
        XCTAssertEqual(roles.last, .citation, "citation 垫底")
        XCTAssertEqual(roles[roles.count - 2], .claim, "claim 在 citation 前面")
    }

    func testMeasuredHeightsOnlyMoveY() {
        let sections = draft(6).sections
        let estimated = CanvasLayoutPacker.pack(sections: sections, canvas: canvas)
        let measured = CanvasLayoutPacker.pack(sections: sections, canvas: canvas,
                                              measuredHeights: sections.map { _ in 260 })
        XCTAssertFalse(measured.estimated)
        XCTAssertTrue(estimated.estimated)
        for (index, frame) in measured.frames.enumerated() {
            XCTAssertEqual(frame.x, estimated.frames[index].x, "第二趟不能横向移动")
            XCTAssertEqual(frame.width, estimated.frames[index].width)
            XCTAssertEqual(frame.height, 260, "用实测高度")
        }
        // 但第二趟真的会重排 y：更高的块把同列后面的块推下去
        XCTAssertNotEqual(measured.frames.map(\.y), estimated.frames.map(\.y))
    }

    func testTallerBlockPushesItsOwnColumnDown() {
        let sections = draft(6).sections
        var heights = sections.map { _ -> CGFloat in 120 }
        heights[2] = 400 // 第二列首块变高
        let result = CanvasLayoutPacker.pack(sections: sections, canvas: canvas, measuredHeights: heights)
        let sameColumn = result.frames.indices.filter {
            result.frames[$0].x == result.frames[2].x && $0 != 2 && $0 != result.order.first
        }
        for index in sameColumn where result.frames[index].y > result.frames[2].y {
            XCTAssertGreaterThanOrEqual(result.frames[index].y, result.frames[2].maxY)
        }
        let otherColumns = result.frames.indices.filter { result.frames[$0].x != result.frames[2].x }
        XCTAssertTrue(otherColumns.contains { result.frames[$0].y < 400 }, "别的列不该被这一块拖下去")
    }

    func testNarrowCanvasShrinksColumnsNotFont() {
        let sections = draft(9).sections
        let wide = CanvasLayoutPacker.pack(sections: sections, canvas: Size(width: 2400, height: 1600))
        XCTAssertEqual(wide.columnWidth, 340)

        let medium = CanvasLayoutPacker.pack(sections: sections, canvas: Size(width: 1200, height: 1600))
        XCTAssertEqual(medium.columnWidth, 300, "3 列 340 放不下 → 退一档 300")

        let narrow = CanvasLayoutPacker.pack(sections: sections, canvas: Size(width: 1100, height: 1600))
        XCTAssertEqual(narrow.columnWidth, 260, "再放不下就 260")
    }

    func testOverflowIsFlaggedButFramesStayInside() {
        let sections = draft(12).sections
        let result = CanvasLayoutPacker.pack(sections: sections,
                                             canvas: Size(width: 2400, height: 900),
                                             measuredHeights: sections.map { _ in 500 })
        XCTAssertTrue(result.overflowed, "内容比画布高就该说出来")
        for (index, frame) in result.frames.enumerated() {
            XCTAssertTrue(frame.isInside(canvasSize: Size(width: 2400, height: 900)), "第 \(index) 块出界: \(frame)")
        }
    }

    func testEstimatedHeightGrowsWithText() {
        let short = CanvasLayoutPacker.estimatedHeight(text: "一行", width: 340)
        let long = CanvasLayoutPacker.estimatedHeight(text: String(repeating: "字", count: 600), width: 340)
        XCTAssertEqual(short, 44 + 17.4, accuracy: 1.5, "一行 ≈ 44 + 17.4")
        XCTAssertGreaterThan(long, short * 5, "600 字该估出很多行")
        XCTAssertGreaterThanOrEqual(short, Frame.minHeight)
    }

    func testSingleSectionStillGetsAFrame() {
        let result = CanvasLayoutPacker.pack(sections: [section("只有一块")], canvas: canvas)
        XCTAssertEqual(result.frames.count, 1)
        XCTAssertEqual(result.columns, 1)
        XCTAssertTrue(result.frames[0].isInside(canvasSize: canvas))
    }
}

// MARK: - 一轮一条 ChangeSet

@MainActor
final class TurnTests: XCTestCase {

    private func makeStore() -> CanvasStore { CanvasStore() }

    func testTurnIsOneChangeSetAndOneUndo() throws {
        let store = makeStore()
        let plan = DraftComposer.plan(draft(6), sources: [])
        let session = UUID()
        let result = try store.applyTurn(origin: .agent(session: session), intent: "整理测试画布") { turn in
            _ = try turn.createCanvas(title: plan.title, size: plan.size)
            var ids: [BlockID] = []
            for block in plan.blocks {
                let id = try turn.addBlock(kind: block.kind,
                                           frame: plan.layout.frames[ids.count],
                                           title: block.title,
                                           text: block.text)
                try turn.setStyle(block.style, for: id)
                ids.append(id)
            }
            for relation in plan.relations {
                try turn.addRelation(from: ids[relation.from], to: ids[relation.to], label: relation.label)
            }
            try turn.setTags(plan.tags)
        }

        let canvasID = try XCTUnwrap(result.newID.map(CanvasID.init(raw:)))
        XCTAssertEqual(store.blocks(in: canvasID).count, 6)
        XCTAssertEqual(store.relations(in: canvasID).count, 2)
        XCTAssertEqual(store.tags(of: canvasID).map(\.name), ["测试"])

        // 全部事件共用一个 cs
        let events = store.events(of: canvasID)
        let csIDs = Set(events.map(\.cs))
        XCTAssertEqual(csIDs, [result.changeSet.id], "整轮必须只属于一个 ChangeSet")
        // createCanvas + (addBlock + setBlockStyle)×6 + addRelation×2 + (tagCreate + tagsSet)
        XCTAssertGreaterThanOrEqual(events.count, 1 + 6 * 2 + 2)
        XCTAssertTrue(events.allSatisfy {
            if case .agent = $0.origin { return true }
            return false
        }, "origin 必须记成 agent，别抢人的身份")

        // 一次 ⌘Z 撤整轮
        XCTAssertTrue(store.canUndo(canvasID))
        XCTAssertNotNil(try store.undo(canvasID))
        XCTAssertNil(store.canvas(canvasID), "一次撤销就该回到「没有这张画布」")
        XCTAssertTrue(store.blocks(in: canvasID).isEmpty)
        XCTAssertFalse(store.canUndo(canvasID), "不该需要撤第二次")
    }

    /// §3.4：量高后的 `setFrames` 追加进**同一个** ChangeSet，仍是一次撤销。
    func testSecondPassAppendsToTheSameChangeSet() throws {
        let store = makeStore()
        let plan = DraftComposer.plan(draft(6), sources: [])
        let result = try store.applyTurn(origin: .agent(session: UUID())) { turn in
            _ = try turn.createCanvas(title: plan.title, size: plan.size)
            for (index, block) in plan.blocks.enumerated() {
                _ = try turn.addBlock(kind: block.kind, frame: plan.layout.frames[index],
                                      title: block.title, text: block.text)
            }
        }
        let canvasID = try XCTUnwrap(result.newID.map(CanvasID.init(raw:)))

        let ids = store.blocks(in: canvasID).map(\.id)
        let repacked = CanvasLayoutPacker.pack(sections: draft(6).sections,
                                               canvas: plan.size,
                                               measuredHeights: ids.map { _ in 300 })
        let before = store.events(of: canvasID).count
        XCTAssertNotNil(try store.continueTurn(result.changeSet.id, canvasID: canvasID,
                                               origin: .agent(session: UUID())) { turn in
            try turn.setFrames(zip(ids, repacked.frames).map { FrameUpdate(id: $0, frame: $1) })
        })

        XCTAssertGreaterThan(store.events(of: canvasID).count, before)
        XCTAssertEqual(Set(store.events(of: canvasID).map(\.cs)), [result.changeSet.id], "第二趟不许开新 cs")
        XCTAssertEqual(store.blocks(in: canvasID).map(\.frame.height), Array(repeating: CGFloat(300), count: 6))

        XCTAssertNotNil(try store.undo(canvasID))
        XCTAssertNil(store.canvas(canvasID), "两趟一起撤掉")
    }

    /// 撤销之后到达的第二趟**不许**把内容写回来。
    func testSecondPassAfterUndoIsIgnored() throws {
        let store = makeStore()
        let result = try store.applyTurn(origin: .agent(session: UUID())) { turn in
            _ = try turn.createCanvas(title: "会被撤掉的画布", size: Size(CanvasDefaults.size))
            _ = try turn.addBlock(kind: .text, frame: Frame(x: 80, y: 80, width: 340, height: 120),
                                  text: "内容")
        }
        let canvasID = try XCTUnwrap(result.newID.map(CanvasID.init(raw:)))
        _ = try store.undo(canvasID)
        XCTAssertNil(store.canvas(canvasID))

        let second = try store.continueTurn(result.changeSet.id, canvasID: canvasID) { turn in
            let id = try XCTUnwrap(store.blocks(in: canvasID).first?.id)
            try turn.setFrames([FrameUpdate(id: id, frame: Frame(x: 80, y: 80, width: 340, height: 200))])
        }
        XCTAssertNil(second, "已撤销的一轮不接受追加")
        XCTAssertNil(store.canvas(canvasID), "撤销过的内容不许诈尸")
    }

    /// 选中的是一张空画布（刚 ⌘N）：`useCanvas` 写进这张并改标题，不另建；一次撤销整轮回滚。
    func testUseCanvasFillsExistingEmptyCanvasInOneTurn() throws {
        let store = makeStore()
        let existing = try TestRig.canvas(store, title: "画布 2")
        let before = store.canvases(includingArchived: true).count
        let beforeEvents = store.events(of: existing).count
        let result = try store.applyTurn(origin: .agent(session: UUID()), intent: "整理 新画布") { turn in
            try turn.useCanvas(existing, title: "新标题")
            _ = try turn.addBlock(kind: .text, frame: Frame(x: 80, y: 80, width: 340, height: 120),
                                  title: "第一块", text: "内容")
            try turn.setTags(["标签"])
        }
        XCTAssertEqual(store.canvases(includingArchived: true).count, before, "不该另建画布")
        XCTAssertEqual(store.canvas(existing)?.title, "新标题")
        XCTAssertEqual(store.blocks(in: existing).count, 1)
        let added = store.events(of: existing).dropFirst(beforeEvents)
        XCTAssertFalse(added.isEmpty)
        XCTAssertTrue(added.allSatisfy { $0.cs == result.changeSet.id },
                      "改名 + 落块 + 标签 全在同一条 ChangeSet")

        XCTAssertNotNil(try store.undo(existing, now: TestRig.t0))
        XCTAssertEqual(store.canvas(existing)?.title, "画布 2", "一次撤销整轮回滚")
        XCTAssertTrue(store.blocks(in: existing).isEmpty)
    }

    /// 中途失败 → 一条事件都不落，画布零残留（§5.4）。
    func testFailedTurnRollsBackCompletely() throws {
        let store = makeStore()
        XCTAssertThrowsError(try store.applyTurn(origin: .agent(session: UUID())) { turn in
            _ = try turn.createCanvas(title: "半成品", size: Size(CanvasDefaults.size))
            _ = try turn.addBlock(kind: .text, frame: Frame(x: 80, y: 80, width: 340, height: 120), text: "一块")
            // 越界的块：命令层拒绝 → 整轮回滚
            _ = try turn.addBlock(kind: .text, frame: Frame(x: 5000, y: 80, width: 340, height: 120), text: "出界")
        }, "越界帧必须抛错") { error in
            guard case CommandError.frameOutsideCanvas = error else {
                return XCTFail("抛的是 \(error)")
            }
        }
        XCTAssertTrue(store.canvases(includingArchived: true).isEmpty, "失败的回合不能留下画布")
    }
}
