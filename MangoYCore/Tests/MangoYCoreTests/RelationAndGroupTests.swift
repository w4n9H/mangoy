import XCTest
@testable import MangoYCore

@MainActor
final class RelationAndGroupTests: XCTestCase {
    func testDuplicateRelationIsRejected() throws {
        let store = TestRig.store()
        let canvas = try TestRig.canvas(store)
        let a = try TestRig.block(store, canvas: canvas, frame: Frame(x: 0, y: 0, width: 200, height: 100))
        let b = try TestRig.block(store, canvas: canvas, frame: Frame(x: 400, y: 0, width: 200, height: 100))

        try store.apply(.addRelation(from: a, to: b, label: .supports, bidirectional: false), now: TestRig.t0)
        XCTAssertEqual(store.relations(in: canvas).count, 1)

        XCTAssertThrowsError(
            try store.apply(.addRelation(from: a, to: b, label: .supports, bidirectional: true), now: TestRig.t0)
        ) { error in
            XCTAssertEqual(error as? CommandError, .relationDuplicate(.supports))
        }
        // 换个语义标签是合法的另一条关系
        try store.apply(.addRelation(from: a, to: b, label: .contrasts, bidirectional: false), now: TestRig.t0)
        XCTAssertEqual(store.relations(in: canvas).count, 2)
    }

    func testRelationToItselfAndAcrossCanvasIsRejected() throws {
        let store = TestRig.store()
        let canvasA = try TestRig.canvas(store, title: "A")
        let canvasB = try TestRig.canvas(store, title: "B")
        let a1 = try TestRig.block(store, canvas: canvasA, frame: Frame(x: 0, y: 0, width: 200, height: 100))
        let b1 = try TestRig.block(store, canvas: canvasB, frame: Frame(x: 0, y: 0, width: 200, height: 100))

        XCTAssertThrowsError(
            try store.apply(.addRelation(from: a1, to: a1, label: .extends, bidirectional: false), now: TestRig.t0)
        ) { error in
            XCTAssertEqual(error as? CommandError, .relationSameBlock)
        }

        XCTAssertThrowsError(
            try store.apply(.addRelation(from: a1, to: b1, label: .extends, bidirectional: false), now: TestRig.t0)
        ) { error in
            XCTAssertEqual(error as? CommandError, .relationCrossCanvas)
        }
        XCTAssertTrue(store.relations(in: canvasA).isEmpty)
        XCTAssertTrue(store.relations(in: canvasB).isEmpty)
    }

    func testDeletingBlockRemovesItsRelations() throws {
        let store = TestRig.store()
        let canvas = try TestRig.canvas(store)
        let a = try TestRig.block(store, canvas: canvas, frame: Frame(x: 0, y: 0, width: 200, height: 100))
        let b = try TestRig.block(store, canvas: canvas, frame: Frame(x: 400, y: 0, width: 200, height: 100))
        try store.apply(.addRelation(from: a, to: b, label: .cites, bidirectional: true), now: TestRig.t0)

        try store.apply(.deleteBlocks([a]), now: TestRig.t0)
        XCTAssertNil(store.block(a))
        XCTAssertNotNil(store.block(b))
        XCTAssertTrue(store.relations(in: canvas).isEmpty, "删块必须连带清掉挂在它身上的关系")
    }

    func testDeletingGroupUngroupsChildrenInsteadOfDeletingThem() throws {
        let store = TestRig.store()
        let canvas = try TestRig.canvas(store)
        let group = try TestRig.block(
            store,
            canvas: canvas,
            frame: Frame(x: 0, y: 0, width: 800, height: 400),
            kind: .group
        )
        let first = try TestRig.block(store, canvas: canvas, frame: Frame(x: 20, y: 20, width: 200, height: 100))
        let second = try TestRig.block(store, canvas: canvas, frame: Frame(x: 260, y: 20, width: 200, height: 100))

        try store.apply(.setGroup(blocks: [first, second], group: group), now: TestRig.t0)
        XCTAssertEqual(store.block(first)?.groupID, group)
        XCTAssertEqual(store.block(second)?.groupID, group)

        try store.apply(.deleteBlocks([group]), now: TestRig.t0)
        XCTAssertNil(store.block(group))
        XCTAssertNotNil(store.block(first), "删分组不能顺手删掉子块")
        XCTAssertNil(store.block(first)?.groupID)
        XCTAssertNil(store.block(second)?.groupID)
    }

    func testGroupTargetMustBeAGroupBlock() throws {
        let store = TestRig.store()
        let canvas = try TestRig.canvas(store)
        let plain = try TestRig.block(store, canvas: canvas, frame: Frame(x: 0, y: 0, width: 200, height: 100))
        let other = try TestRig.block(store, canvas: canvas, frame: Frame(x: 400, y: 0, width: 200, height: 100))

        XCTAssertThrowsError(try store.apply(.setGroup(blocks: [other], group: plain), now: TestRig.t0)) { error in
            XCTAssertEqual(error as? CommandError, .groupTargetInvalid(plain))
        }
    }

    func testTagsAreSharedByNameNotDuplicated() throws {
        let store = TestRig.store()
        let canvas = try TestRig.canvas(store)

        try store.apply(.setCanvasTags(canvas, ["知识管理", "Agent", " 知识管理 "]), now: TestRig.t0)
        XCTAssertEqual(store.tags(of: canvas).map(\.name).sorted(), ["Agent", "知识管理"])

        // 第二次给另一张画布打同名标签 → 复用，不新建
        let second = try TestRig.canvas(store, title: "第二张")
        try store.apply(.setCanvasTags(second, ["Agent"]), now: TestRig.t0)
        XCTAssertEqual(store.state.tags.count, 2)
        XCTAssertEqual(store.tags(of: second).map(\.name), ["Agent"])
    }
}

@MainActor
final class GroupCommandTests: XCTestCase {
    func testGroupBlocksIsOneUndoableStep() throws {
        let store = TestRig.store()
        let canvas = try TestRig.canvas(store)
        let a = try TestRig.block(store, canvas: canvas, frame: Frame(x: 100, y: 100, width: 200, height: 100))
        let b = try TestRig.block(store, canvas: canvas, frame: Frame(x: 400, y: 100, width: 200, height: 100))

        let result = try store.apply(.groupBlocks([a, b]), now: TestRig.t0)
        let groupID = BlockID(raw: try XCTUnwrap(result.newID))

        XCTAssertEqual(result.changeSet.events.count, 2, "建组 + 编组必须同属一个 ChangeSet")
        XCTAssertEqual(store.block(groupID)?.kind, .group)
        XCTAssertEqual(store.block(a)?.groupID, groupID)
        XCTAssertEqual(store.block(b)?.groupID, groupID)

        let groupFrame = try XCTUnwrap(store.block(groupID)?.frame)
        XCTAssertLessThanOrEqual(groupFrame.x, 100)
        XCTAssertGreaterThanOrEqual(groupFrame.maxX, 600, "分组块要罩住两个子块")

        try store.undo(canvas, now: TestRig.t0)
        XCTAssertNil(store.block(groupID), "一次撤销要同时撤掉建组与编组")
        XCTAssertNil(store.block(a)?.groupID)
        XCTAssertNotNil(store.block(a))
    }
}
