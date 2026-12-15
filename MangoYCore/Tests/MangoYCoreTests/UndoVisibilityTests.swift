import XCTest
@testable import MangoYCore

/// P3 §5 撤销可见化：store 单口回答「哪条在栈顶」「哪条撤了」「哪条能重做」，右栏只读它。
@MainActor
final class UndoVisibilityTests: XCTestCase {

    func testIsUndoableTracksTopAndUndoneFlips() throws {
        let store = TestRig.store()
        let canvas = try TestRig.canvas(store)
        let a = try TestRig.block(store, canvas: canvas, text: "v0")
        let result = try store.applyTurn(origin: .agent(session: UUID()), intent: "编辑画布", now: TestRig.t0) { turn in
            try turn.updateText("v1", for: a)
        }
        let cs = result.changeSet.id

        XCTAssertEqual(store.topUndoChangeSet(canvas), cs)
        XCTAssertTrue(store.isUndoable(cs, canvasID: canvas))
        XCTAssertFalse(store.isUndone(cs, canvasID: canvas))
        XCTAssertNil(store.topRedoChangeSet(canvas))

        try store.undo(target: cs, canvasID: canvas, now: TestRig.t0)
        XCTAssertTrue(store.isUndone(cs, canvasID: canvas))
        XCTAssertFalse(store.isUndoable(cs, canvasID: canvas))
        XCTAssertEqual(store.topRedoChangeSet(canvas), cs)
        XCTAssertEqual(store.block(a)?.text, "v0")

        try store.redo(canvas, now: TestRig.t0)
        XCTAssertFalse(store.isUndone(cs, canvasID: canvas))
        XCTAssertTrue(store.isUndoable(cs, canvasID: canvas))
        XCTAssertEqual(store.block(a)?.text, "v1")
    }

    func testFiveTurnsUndoWalksBackOneTurnAtATime() throws {
        let store = TestRig.store()
        let canvas = try TestRig.canvas(store)
        let a = try TestRig.block(store, canvas: canvas, text: "v0")
        var changeSets: [UUID] = []
        for index in 1...5 {
            let result = try store.applyTurn(origin: .agent(session: UUID()), intent: "编辑画布", now: TestRig.t0) { turn in
                try turn.updateText("v\(index)", for: a)
            }
            changeSets.append(result.changeSet.id)
        }

        for index in 0..<5 {
            XCTAssertTrue(store.isUndoable(changeSets[index], canvasID: canvas) == (index == 4),
                          "只有栈顶那一轮 isUndoable")
        }

        // 逐轮撤销：每撤一次回到上一轮末
        for index in (0..<5).reversed() {
            XCTAssertEqual(store.block(a)?.text, "v\(index + 1)")
            try store.undo(canvas, now: TestRig.t0)
            XCTAssertTrue(store.isUndone(changeSets[index], canvasID: canvas))
            XCTAssertEqual(store.block(a)?.text, "v\(index)")
        }
        XCTAssertFalse(store.isUndoable(changeSets[0], canvasID: canvas), "五轮撤完，栈顶回到铺场那两步")
        XCTAssertFalse(changeSets.contains { store.topUndoChangeSet(canvas) == $0 })

        // 重做一次回到 v1
        try store.redo(canvas, now: TestRig.t0)
        XCTAssertEqual(store.block(a)?.text, "v1")
        XCTAssertFalse(store.isUndone(changeSets[0], canvasID: canvas))
    }

    func testNewWriteClearsRedoButKeepsUndoneHistory() throws {
        let store = TestRig.store()
        let canvas = try TestRig.canvas(store)
        let a = try TestRig.block(store, canvas: canvas, text: "v0")
        let one = try store.applyTurn(origin: .agent(session: UUID()), intent: "编辑画布", now: TestRig.t0) { turn in
            try turn.updateText("v1", for: a)
        }.changeSet.id
        _ = try store.applyTurn(origin: .agent(session: UUID()), intent: "编辑画布", now: TestRig.t0) { turn in
            try turn.updateText("v2", for: a)
        }
        try store.undo(canvas, now: TestRig.t0)
        XCTAssertNotNil(store.topRedoChangeSet(canvas))

        let three = try store.applyTurn(origin: .agent(session: UUID()), intent: "编辑画布", now: TestRig.t0) { turn in
            try turn.updateText("v3", for: a)
        }.changeSet.id
        XCTAssertNil(store.topRedoChangeSet(canvas), "新写操作清空重做栈")
        XCTAssertTrue(store.isUndoable(three, canvasID: canvas))
        XCTAssertFalse(store.isUndone(one, canvasID: canvas))
    }

    func testAgentActionCountCountsCanvasWritesOnly() {
        let turn = AgentTurn(id: UUID(), input: .input("改一下"), steps: [
            .tool("read", summary: "a.md", status: .ok),
            .tool("canvas.get", summary: "b2", status: .ok),
            .tool("canvas.update_text", summary: "b2 · 10 字", status: .ok),
            .tool("canvas.add_relation", summary: "加 b2→b3 · 支持", status: .ok),
            .thinking("再检查一下"),
        ], outputs: [.output("好了")])
        XCTAssertEqual(turn.actionCount, 2)

        let dag = AgentTurn(id: UUID(), input: .input("Doris"), steps: [
            .tool("web_search", summary: "Doris compaction", status: .ok),
            .tool("canvas", summary: "落块 9 块 · 8 条关系", status: .ok),
        ], outputs: [.output("已生成")])
        XCTAssertEqual(dag.actionCount, 1, "新建画布的落块行算一次动作")
    }
}
