import XCTest
@testable import MangoYCore

/// P4 §4.2 / §9.1 #4：跨画布显式关联（Graph 的实线）
@MainActor
final class CanvasLinkTests: XCTestCase {
    func testLinkEventLandsInFromCanvasStream() throws {
        let store = TestRig.store()
        let a = try TestRig.canvas(store, title: "A")
        let b = try TestRig.canvas(store, title: "B")

        let result = try store.apply(
            .linkCanvases(from: a, to: b, label: .supports, bidirectional: true),
            now: TestRig.t0
        )
        let linkID = CanvasLinkID(raw: try XCTUnwrap(result.newID))

        XCTAssertEqual(store.canvasLinks().count, 1)
        XCTAssertEqual(store.canvasLinks().first?.id, linkID)
        XCTAssertEqual(result.changeSet.canvasID, a, "事件记在 from 画布的流里")

        guard case .canvasLink(let link)? = store.events(of: a).last?.op else {
            return XCTFail("from 画布流最后一条必须是 canvasLink")
        }
        XCTAssertEqual(link.from, a)
        XCTAssertEqual(link.to, b)
        XCTAssertTrue(store.events(of: b).allSatisfy { event in
            if case .canvasLink = event.op { return false }
            return true
        }, "to 画布流里不能重复记这条边")
    }

    func testLinkValidationRejectsSelfDuplicateAndArchived() throws {
        let store = TestRig.store()
        let a = try TestRig.canvas(store, title: "A")
        let b = try TestRig.canvas(store, title: "B")

        XCTAssertThrowsError(
            try store.apply(.linkCanvases(from: a, to: a, label: .supports, bidirectional: false), now: TestRig.t0)
        ) { error in
            XCTAssertEqual(error as? CommandError, .canvasLinkSameCanvas)
        }

        try store.apply(.linkCanvases(from: a, to: b, label: .cites, bidirectional: false), now: TestRig.t0)
        // 同标签不分方向、不分谁为 from 都算重复
        XCTAssertThrowsError(
            try store.apply(.linkCanvases(from: b, to: a, label: .cites, bidirectional: true), now: TestRig.t0)
        ) { error in
            XCTAssertEqual(error as? CommandError, .canvasLinkDuplicate(.cites))
        }
        // 换个语义标签是另一条边
        try store.apply(.linkCanvases(from: b, to: a, label: .contrasts, bidirectional: false), now: TestRig.t0)
        XCTAssertEqual(store.canvasLinks().count, 2)

        try store.apply(.archiveCanvas(b, true), now: TestRig.t0)
        let c = try TestRig.canvas(store, title: "C")
        XCTAssertThrowsError(
            try store.apply(.linkCanvases(from: a, to: b, label: .supports, bidirectional: false), now: TestRig.t0)
        ) { error in
            XCTAssertEqual(error as? CommandError, .canvasLinkArchived(b))
        }
        XCTAssertThrowsError(
            try store.apply(.linkCanvases(from: c, to: b, label: .supports, bidirectional: false), now: TestRig.t0)
        ) { error in
            XCTAssertEqual(error as? CommandError, .canvasLinkArchived(b))
        }
    }

    func testUnlinkRemovesLink() throws {
        let store = TestRig.store()
        let a = try TestRig.canvas(store, title: "A")
        let b = try TestRig.canvas(store, title: "B")
        let result = try store.apply(
            .linkCanvases(from: a, to: b, label: .extends, bidirectional: false),
            now: TestRig.t0
        )
        let linkID = CanvasLinkID(raw: try XCTUnwrap(result.newID))

        try store.apply(.unlinkCanvases(linkID), now: TestRig.t0)
        XCTAssertTrue(store.canvasLinks().isEmpty)

        XCTAssertThrowsError(
            try store.apply(.unlinkCanvases(linkID), now: TestRig.t0)
        ) { error in
            XCTAssertEqual(error as? CommandError, .canvasLinkNotFound(linkID))
        }
    }

    func testUndoRedoOfLink() throws {
        let store = TestRig.store()
        let a = try TestRig.canvas(store, title: "A")
        let b = try TestRig.canvas(store, title: "B")
        try store.apply(.linkCanvases(from: a, to: b, label: .supports, bidirectional: false), now: TestRig.t0)
        XCTAssertEqual(store.canvasLinks().count, 1)

        try store.undo(a, now: TestRig.t0)
        XCTAssertTrue(store.canvasLinks().isEmpty, "⌘Z 从 from 画布撤掉连续边")
        try store.redo(a, now: TestRig.t0)
        XCTAssertEqual(store.canvasLinks().count, 1, "⌘⇧Z 恢复")
    }

    func testDeletingEitherCanvasRemovesLink() throws {
        let store = TestRig.store()
        let a = try TestRig.canvas(store, title: "A")
        let b = try TestRig.canvas(store, title: "B")
        let c = try TestRig.canvas(store, title: "C")
        try store.apply(.linkCanvases(from: a, to: b, label: .supports, bidirectional: false), now: TestRig.t0)
        try store.apply(.linkCanvases(from: b, to: c, label: .cites, bidirectional: false), now: TestRig.t0)
        XCTAssertEqual(store.canvasLinks().count, 2)

        try store.apply(.deleteCanvas(b), now: TestRig.t0)
        XCTAssertTrue(store.canvasLinks().isEmpty, "删任意一端画布，挂在两端的边一起消失")
    }

    func testProjectionRoundTripsCanvasLinksAndClearOnDelete() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("mangoy-link-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let projection = try Projection(databaseURL: root.appendingPathComponent("mangoy.db"))

        let store = TestRig.store()
        let a = try TestRig.canvas(store, title: "A")
        let b = try TestRig.canvas(store, title: "B")
        let result = try store.apply(
            .linkCanvases(from: a, to: b, label: .cites, bidirectional: true),
            now: TestRig.t0
        )
        let linkID = CanvasLinkID(raw: try XCTUnwrap(result.newID))

        try projection.apply(store.events(of: a), canvas: a)
        try projection.apply(store.events(of: b), canvas: b)

        let loaded = try projection.loadState()
        XCTAssertEqual(loaded.canvasLinks.count, 1)
        XCTAssertEqual(loaded.canvasLinks[linkID]?.from, a)
        XCTAssertEqual(loaded.canvasLinks[linkID]?.to, b)
        XCTAssertEqual(loaded.canvasLinks[linkID]?.label, .cites)
        XCTAssertEqual(loaded.canvasLinks[linkID]?.bidirectional, true)

        // 撤销后整画布重建：被跳过的 cs 对应的边必须消失
        _ = try store.undo(a, now: TestRig.t0)
        let undoEvent = try XCTUnwrap(store.events(of: a).last)
        let cs = try XCTUnwrap(store.events(of: a).dropLast().last?.cs)
        try projection.rebuild(a, from: store.events(of: a), skipping: [cs])
        XCTAssertTrue(try projection.loadState().canvasLinks.isEmpty, "rebuild 跳过已撤 cs，link 行跟着消失")
        XCTAssertEqual(undoEvent.op, .undo(cs))

        // 重建回来
        try store.redo(a, now: TestRig.t0)
        try projection.rebuild(a, from: store.events(of: a), skipping: [])
        XCTAssertEqual(try projection.loadState().canvasLinks.count, 1, "重建后边恢复")

        // 删任一端画布：forget 清掉两端方向的关联
        try projection.forget(b)
        XCTAssertTrue(try projection.loadState().canvasLinks.isEmpty, "删画布必须连带清指向它的 canvas_links")
    }
}
