import XCTest
@testable import MangoYCore

@MainActor
final class DuplicateTests: XCTestCase {
    func testDuplicateCopiesBlocksRelationsAndGroupsWithNewIDs() throws {
        let store = TestRig.store()
        let canvas = try TestRig.canvas(store, title: "原件")
        let a = try TestRig.block(store, canvas: canvas, frame: Frame(x: 0, y: 0, width: 200, height: 100), text: "A")
        let b = try TestRig.block(store, canvas: canvas, frame: Frame(x: 400, y: 0, width: 200, height: 100), text: "B")
        try store.apply(.addRelation(from: a, to: b, label: .supports, bidirectional: true), now: TestRig.t0)
        try store.apply(.setCanvasTags(canvas, ["知识管理"]), now: TestRig.t0)

        let result = try store.apply(.duplicateCanvas(canvas), now: TestRig.t0)
        let copyID = CanvasID(raw: try XCTUnwrap(result.newID))

        XCTAssertNotEqual(copyID, canvas)
        XCTAssertEqual(store.canvas(copyID)?.title, "原件 副本")

        let copies = store.blocks(in: copyID)
        XCTAssertEqual(copies.map(\.text).sorted(), ["A", "B"])
        XCTAssertTrue(copies.allSatisfy { $0.canvasID == copyID })
        // 新 ID 全套：副本里的块不能和原件共用一个 id
        let originals = Set(store.blocks(in: canvas).map(\.id))
        XCTAssertTrue(copies.allSatisfy { !originals.contains($0.id) })

        let copyRelations = store.relations(in: copyID)
        XCTAssertEqual(copyRelations.count, 1)
        XCTAssertTrue(copyRelations[0].bidirectional)
        XCTAssertEqual(copyRelations[0].label, .supports)
        // 关系两端必须落在副本自己的块上
        let copyBlockIDs = Set(copies.map(\.id))
        XCTAssertTrue(copyBlockIDs.contains(copyRelations[0].from))
        XCTAssertTrue(copyBlockIDs.contains(copyRelations[0].to))

        XCTAssertEqual(store.tags(of: copyID).map(\.name), ["知识管理"])
    }

    func testEditingCopyDoesNotTouchOriginal() throws {
        let store = TestRig.store()
        let canvas = try TestRig.canvas(store)
        let block = try TestRig.block(store, canvas: canvas, text: "原文")
        let copy = CanvasID(raw: try XCTUnwrap(try store.apply(.duplicateCanvas(canvas), now: TestRig.t0).newID))
        let copiedBlock = try XCTUnwrap(store.blocks(in: copy).first)

        try store.apply(.updateBlockText(copiedBlock.id, "改过的副本"), now: TestRig.t0)

        XCTAssertEqual(store.block(block)?.text, "原文")
        XCTAssertEqual(store.block(copiedBlock.id)?.text, "改过的副本")
    }

    func testDuplicateIsOneUndoStep() throws {
        let store = TestRig.store()
        let canvas = try TestRig.canvas(store)
        try TestRig.block(store, canvas: canvas, text: "A")
        try TestRig.block(store, canvas: canvas, frame: Frame(x: 400, y: 0, width: 200, height: 100), text: "B")

        let copy = CanvasID(raw: try XCTUnwrap(try store.apply(.duplicateCanvas(canvas), now: TestRig.t0).newID))
        XCTAssertNotNil(store.canvas(copy))

        try store.undo(copy, now: TestRig.t0)
        XCTAssertNil(store.canvas(copy), "复制是一步：撤销后副本整张消失")
        XCTAssertNotNil(store.canvas(canvas))
        XCTAssertEqual(store.blocks(in: canvas).count, 2)
    }
}
