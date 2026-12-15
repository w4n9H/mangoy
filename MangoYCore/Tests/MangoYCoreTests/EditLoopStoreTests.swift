import XCTest
@testable import MangoYCore

/// P2a §5 / §9 第 6、7、10 条的 store 侧：编辑 loop 的 8 个写 op 共用**同一条 ChangeSet**；
/// `undo(target:)` 只在目标是撤销栈顶时生效（loop 失败要"撤掉本轮"，不能撤错别人的一步）。
@MainActor
final class EditLoopStoreTests: XCTestCase {

    func testEightEditOpsShareOneChangeSetAndUndoOnceRevertsAll() throws {
        let store = TestRig.store()
        let canvas = try TestRig.canvas(store)
        let a = try TestRig.block(store, canvas: canvas, frame: Frame(x: 0, y: 0, width: 300, height: 200),
                                  title: "旧标题", text: "旧正文")
        let b = try TestRig.block(store, canvas: canvas, frame: Frame(x: 0, y: 236, width: 300, height: 200),
                                  title: "B", text: "B 正文")

        let origin = Origin.agent(session: UUID())
        // 首个 op：改正文（applyTurn 开一条 cs）
        let first = try store.applyTurn(origin: origin, intent: "编辑画布", now: TestRig.t0) { turn in
            try turn.updateText("新正文", for: a)
        }
        let cs = first.changeSet.id
        // 后面 7 个 op：全部 continueTurn 折进同一条 cs
        try store.continueTurn(cs, canvasID: canvas, origin: origin, intent: "编辑画布", now: TestRig.t0) { turn in
            try turn.renameTitle("新标题", for: a)
            try turn.setStyle(BlockStyle(shape: .note, tint: .sand, fontScale: .medium, align: .leading), for: a)
            try turn.setFrames([FrameUpdate(id: a, frame: Frame(x: 0, y: 0, width: 300, height: 260))])
            try turn.addRelation(from: a, to: b, label: .supports)
            let c = try turn.addBlock(canvas: canvas, kind: .text,
                                      frame: Frame(x: 400, y: 0, width: 300, height: 120), title: "新块", text: "新块正文")
            try turn.updateText("新块改过", for: c)
            try turn.deleteBlocks([b])
        }

        let inCS = store.events(of: canvas).filter { $0.cs == cs }
        XCTAssertEqual(Set(inCS.map(\.cs)), [cs], "8 个 op 的事件必须全挂在同一条 cs 上")
        XCTAssertGreaterThanOrEqual(inCS.count, 8, "8 个 op 至少落 8 条事件，且全在这一条 cs 里")

        // 一次撤销 = 整轮回到指令前
        try store.undo(canvas, now: TestRig.t0)
        XCTAssertEqual(store.block(a)?.text, "旧正文")
        XCTAssertEqual(store.block(a)?.title, "旧标题")
        XCTAssertEqual(store.block(a)?.frame.height, 200)
        XCTAssertNotNil(store.block(b), "被删的 b 也要回来")
        XCTAssertTrue(store.relations(in: canvas).isEmpty)
        XCTAssertEqual(store.blocks(in: canvas).count, 2, "新加的块也一起没了")
        // 铺场 3 条（createCanvas + 两个块）+ 这一轮 1 条 = 再撤 3 次必须到底；
        // 如果 8 个 op 各自占一个撤销位，这里要撤 10 次
        var more = 0
        while store.canUndo(canvas) { try store.undo(canvas, now: TestRig.t0); more += 1 }
        XCTAssertEqual(more, 3, "整轮 8 个 op 只占一个撤销位")
    }

    func testUndoTargetOnlyWorksOnTopOfStack() throws {
        let store = TestRig.store()
        let canvas = try TestRig.canvas(store)
        let a = try TestRig.block(store, canvas: canvas)

        let first = try store.applyTurn(origin: .agent(session: UUID()), intent: "编辑画布", now: TestRig.t0) { turn in
            try turn.updateText("第一轮", for: a)
        }
        let second = try store.applyTurn(origin: .agent(session: UUID()), intent: "编辑画布", now: TestRig.t0) { turn in
            try turn.updateText("第二轮", for: a)
        }

        // 栈顶是 second：拿 first 来撤必须被拒（否则会把 second 一起撤错）
        XCTAssertNil(try store.undo(target: first.changeSet.id, canvasID: canvas, now: TestRig.t0))
        XCTAssertEqual(store.block(a)?.text, "第二轮", "被拒时状态不能动")

        // 栈顶就是 second：生效
        XCTAssertNotNil(try store.undo(target: second.changeSet.id, canvasID: canvas, now: TestRig.t0))
        XCTAssertEqual(store.block(a)?.text, "第一轮")

        // 已经撤过的再撤一次 → nil
        XCTAssertNil(try store.undo(target: second.changeSet.id, canvasID: canvas, now: TestRig.t0))
    }

    func testUndoTargetRollsBackEverythingTheTurnWrote() throws {
        let store = TestRig.store()
        let canvas = try TestRig.canvas(store)
        let a = try TestRig.block(store, canvas: canvas, text: "原文")
        let before = store.blocks(in: canvas).map(\.text)

        let origin = Origin.agent(session: UUID())
        let turn = try store.applyTurn(origin: origin, intent: "编辑画布", now: TestRig.t0) { turn in
            try turn.updateText("改了一半", for: a)
        }
        try store.continueTurn(turn.changeSet.id, canvasID: canvas, origin: origin, intent: "编辑画布", now: TestRig.t0) { turn in
            try turn.addBlock(canvas: canvas, kind: .text,
                              frame: Frame(x: 0, y: 400, width: 300, height: 120), title: nil, text: "半路加的块")
        }
        XCTAssertEqual(store.blocks(in: canvas).count, 2)

        XCTAssertNotNil(try store.undo(target: turn.changeSet.id, canvasID: canvas, now: TestRig.t0))
        XCTAssertEqual(store.blocks(in: canvas).map(\.text), before, "半路加的块与改了一半的正文都要消失")
    }

    func testContinueTurnAfterUndoIsRefused() throws {
        let store = TestRig.store()
        let canvas = try TestRig.canvas(store)
        let a = try TestRig.block(store, canvas: canvas)

        let turn = try store.applyTurn(origin: .agent(session: UUID()), intent: "编辑画布", now: TestRig.t0) { turn in
            try turn.updateText("会被撤回", for: a)
        }
        try store.undo(canvas, now: TestRig.t0)

        let late = try store.continueTurn(turn.changeSet.id, canvasID: canvas, origin: .agent(session: UUID()),
                                          intent: "编辑画布", now: TestRig.t0) { turn in
            try turn.updateText("诈尸", for: a)
        }
        XCTAssertNil(late, "这一轮已被撤销，后续 continueTurn 不能再写进去")
        XCTAssertEqual(store.block(a)?.text, "内容", "已撤销的内容不能诈尸")
    }
}
