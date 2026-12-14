import XCTest
@testable import MangoYCore

/// 撤销/重做的语义：**按 ChangeSet 整组**，且撤销本身是一条事件（D1）。
@MainActor
final class UndoTests: XCTestCase {
    func testBatchMoveUndoesAsOneStep() throws {
        let store = TestRig.store()
        let canvas = try TestRig.canvas(store)
        let a = try TestRig.block(store, canvas: canvas, frame: Frame(x: 0, y: 0, width: 200, height: 100))
        let b = try TestRig.block(store, canvas: canvas, frame: Frame(x: 300, y: 0, width: 200, height: 100))
        let c = try TestRig.block(store, canvas: canvas, frame: Frame(x: 600, y: 0, width: 200, height: 100))

        let moved = [
            FrameUpdate(id: a, frame: Frame(x: 0, y: 500, width: 200, height: 100)),
            FrameUpdate(id: b, frame: Frame(x: 300, y: 500, width: 200, height: 100)),
            FrameUpdate(id: c, frame: Frame(x: 600, y: 500, width: 200, height: 100)),
        ]
        try store.apply(.setFrames(moved), now: TestRig.t0)
        XCTAssertEqual(store.block(a)?.frame.y, 500)

        try store.undo(canvas, now: TestRig.t0)
        XCTAssertEqual(store.block(a)?.frame.y, 0, "一次拖三个块 = 一步撤销")
        XCTAssertEqual(store.block(b)?.frame.y, 0)
        XCTAssertEqual(store.block(c)?.frame.y, 0)

        try store.redo(canvas, now: TestRig.t0)
        XCTAssertEqual(store.block(a)?.frame.y, 500)
        XCTAssertEqual(store.block(c)?.frame.y, 500)
    }

    func testUndoAppendsEventInsteadOfDeletingRows() throws {
        let store = TestRig.store()
        let canvas = try TestRig.canvas(store)
        let add = try store.apply(
            .addBlock(
                canvas: canvas,
                kind: .text,
                frame: Frame(x: 0, y: 0, width: 200, height: 100),
                title: nil,
                text: "内容",
                source: nil
            ),
            now: TestRig.t0
        )
        let blockID = BlockID(raw: try XCTUnwrap(add.newID))
        let before = store.events(of: canvas).count

        let undoResult = try XCTUnwrap(try store.undo(canvas, now: TestRig.t0))
        XCTAssertEqual(store.events(of: canvas).count, before + 1, "撤销只能追加，不能删行")

        guard case .undo(let target) = store.events(of: canvas).last?.op else {
            return XCTFail("最后一条必须是 undo 事件")
        }
        XCTAssertEqual(target, add.changeSet.id, "undo 指向被撤销的那一组")
        XCTAssertNotEqual(undoResult.changeSet.id, target, "撤销自己也是一组新的 ChangeSet")
        XCTAssertNil(store.block(blockID), "撤销掉的是「建块」这一组")
    }

    func testUndoBeyondHistoryReturnsNil() throws {
        let store = TestRig.store()
        let canvas = try TestRig.canvas(store)
        try TestRig.block(store, canvas: canvas)

        XCTAssertNotNil(try store.undo(canvas, now: TestRig.t0))  // 撤 addBlock
        XCTAssertNotNil(try store.undo(canvas, now: TestRig.t0))  // 再撤 createCanvas
        XCTAssertNil(try store.undo(canvas, now: TestRig.t0), "历史见底就该返回 nil，不能崩也不能静默重复")
        XCTAssertFalse(store.canUndo(canvas))
    }

    func testNewEditAfterUndoClearsRedo() throws {
        let store = TestRig.store()
        let canvas = try TestRig.canvas(store)
        let keep = try TestRig.block(store, canvas: canvas, frame: Frame(x: 0, y: 0, width: 200, height: 100))
        try TestRig.block(store, canvas: canvas, frame: Frame(x: 400, y: 0, width: 200, height: 100))

        try store.undo(canvas, now: TestRig.t0)  // 撤销后建的那个块
        XCTAssertTrue(store.canRedo(canvas))

        try store.apply(.updateBlockText(keep, "新内容"), now: TestRig.t0)
        XCTAssertFalse(store.canRedo(canvas), "撤销后再编辑，重做栈必须清空")
    }

    func testUndoRestoresGroupingAndRelations() throws {
        let store = TestRig.store()
        let canvas = try TestRig.canvas(store)
        let group = try TestRig.block(
            store,
            canvas: canvas,
            frame: Frame(x: 0, y: 0, width: 800, height: 400),
            kind: .group
        )
        let a = try TestRig.block(store, canvas: canvas, frame: Frame(x: 20, y: 20, width: 200, height: 100))
        let b = try TestRig.block(store, canvas: canvas, frame: Frame(x: 260, y: 20, width: 200, height: 100))
        try store.apply(.setGroup(blocks: [a, b], group: group), now: TestRig.t0)
        try store.apply(.addRelation(from: a, to: b, label: .supports, bidirectional: false), now: TestRig.t0)

        try store.undo(canvas, now: TestRig.t0)
        XCTAssertTrue(store.relations(in: canvas).isEmpty)

        try store.undo(canvas, now: TestRig.t0)
        XCTAssertNil(store.block(a)?.groupID, "撤销编组要回到未编组")

        try store.redo(canvas, now: TestRig.t0)
        XCTAssertEqual(store.block(a)?.groupID, group, "重做要按原顺序把编组放回去")
    }
}
