import XCTest
@testable import MangoYCore

/// P4 §7 / 9.2 #9：标签重命名与合并（命令/事件/投影/撤销）
@MainActor
final class TagEditTests: XCTestCase {
    func testRenameTagValidationAndPropagation() throws {
        let store = TestRig.store()
        let a = try TestRig.canvas(store, title: "A")
        let b = try TestRig.canvas(store, title: "B")
        try store.apply(.setCanvasTags(a, ["方法论", "知识管理"]), now: TestRig.t0)
        try store.apply(.setCanvasTags(b, ["方法论"]), now: TestRig.t0)
        let old = try XCTUnwrap(store.tags(of: a).first(where: { $0.name == "方法论" }))

        XCTAssertThrowsError(try store.apply(.renameTag(old.id, "  "), now: TestRig.t0)) { error in
            XCTAssertEqual(error as? CommandError, .emptyTagName)
        }
        XCTAssertThrowsError(try store.apply(.renameTag(old.id, "知识管理"), now: TestRig.t0)) { error in
            XCTAssertEqual(error as? CommandError, .duplicateTagName("知识管理"))
        }
        let missing = TagID()
        XCTAssertThrowsError(try store.apply(.renameTag(missing, "不存在"), now: TestRig.t0)) { error in
            XCTAssertEqual(error as? CommandError, .tagNotFound(missing))
        }

        let renamed = try store.apply(.renameTag(old.id, "研究方法"), now: TestRig.t0)
        XCTAssertEqual(store.tags(of: a).map(\.name), ["知识管理", "研究方法"])
        XCTAssertEqual(store.tags(of: b).map(\.name), ["研究方法"], "共享标签的所有画布跟着变")
        let owner = renamed.changeSet.canvasID
        guard case .tagRename(let id, let name)? = store.events(of: owner).last?.op else {
            return XCTFail("重命名事件必须落在标签使用方的事件流里")
        }
        XCTAssertEqual(id, old.id)
        XCTAssertEqual(name, "研究方法")

        try store.undo(owner, now: TestRig.t0)
        XCTAssertEqual(store.tags(of: a).map(\.name), ["方法论", "知识管理"])
        XCTAssertEqual(store.tags(of: b).map(\.name), ["方法论"])
        try store.redo(owner, now: TestRig.t0)
        XCTAssertEqual(store.tags(of: a).map(\.name), ["知识管理", "研究方法"])
        XCTAssertEqual(store.tags(of: b).map(\.name), ["研究方法"])
    }

    func testMergeTagsAndUndo() throws {
        let store = TestRig.store()
        let a = try TestRig.canvas(store, title: "A")
        let b = try TestRig.canvas(store, title: "B")
        let c = try TestRig.canvas(store, title: "C")
        try store.apply(.setCanvasTags(a, ["方法论", "知识管理"]), now: TestRig.t0)
        try store.apply(.setCanvasTags(b, ["知识管理"]), now: TestRig.t0)
        try store.apply(.setCanvasTags(c, ["方法论"]), now: TestRig.t0)
        let from = try XCTUnwrap(store.tags(of: a).first(where: { $0.name == "方法论" }))
        let into = try XCTUnwrap(store.tags(of: a).first(where: { $0.name == "知识管理" }))

        XCTAssertThrowsError(try store.apply(.mergeTags(from: from.id, into: from.id), now: TestRig.t0)) { error in
            XCTAssertEqual(error as? CommandError, .tagNotFound(from.id))
        }
        let missing = TagID()
        XCTAssertThrowsError(try store.apply(.mergeTags(from: missing, into: into.id), now: TestRig.t0)) { error in
            XCTAssertEqual(error as? CommandError, .tagNotFound(missing))
        }

        let merged = try store.apply(.mergeTags(from: from.id, into: into.id), now: TestRig.t0)
        XCTAssertEqual(store.tags(of: a).map(\.name), ["知识管理"])
        XCTAssertEqual(store.tags(of: b).map(\.name), ["知识管理"])
        XCTAssertEqual(store.tags(of: c).map(\.name), ["知识管理"], "只带 from 标签的画布改挂到 to")
        XCTAssertNil(store.state.tags[from.id], "被合并的标签对象消失")

        let owner = merged.changeSet.canvasID
        guard case .tagMerge(let f, let t)? = store.events(of: owner).last?.op else {
            return XCTFail("合并事件必须落在标签使用方的事件流里")
        }
        XCTAssertEqual(f, from.id)
        XCTAssertEqual(t, into.id)

        try store.undo(owner, now: TestRig.t0)
        XCTAssertEqual(store.tags(of: a).map(\.name), ["方法论", "知识管理"])
        XCTAssertEqual(store.tags(of: b).map(\.name), ["知识管理"])
        XCTAssertEqual(store.tags(of: c).map(\.name), ["方法论"])
        XCTAssertNotNil(store.state.tags[from.id], "撤销合并恢复被合并的标签")

        try store.redo(owner, now: TestRig.t0)
        XCTAssertEqual(store.tags(of: a).map(\.name), ["知识管理"])
        XCTAssertEqual(store.tags(of: c).map(\.name), ["知识管理"])
        XCTAssertNil(store.state.tags[from.id])
    }

    func testProjectionRoundTripsTagEditsAndRebuildAll() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("mangoy-tags-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let projection = try Projection(databaseURL: root.appendingPathComponent("mangoy.db"))

        let store = TestRig.store()
        let a = try TestRig.canvas(store, title: "A")
        let b = try TestRig.canvas(store, title: "B")
        try store.apply(.setCanvasTags(a, ["方法论", "知识管理"]), now: TestRig.t0)
        try store.apply(.setCanvasTags(b, ["方法论"]), now: TestRig.t0)
        let from = try XCTUnwrap(store.tags(of: a).first(where: { $0.name == "方法论" }))
        let into = try XCTUnwrap(store.tags(of: a).first(where: { $0.name == "知识管理" }))
        try store.apply(.renameTag(into.id, "知识管理法"), now: TestRig.t0.addingTimeInterval(1))
        let merged = try store.apply(.mergeTags(from: from.id, into: into.id), now: TestRig.t0.addingTimeInterval(2))

        let streams = [a: store.events(of: a), b: store.events(of: b)]
        try projection.rebuildAll(streams)
        var loaded = try projection.loadState()
        XCTAssertEqual(loaded.tags, store.state.tags)
        XCTAssertEqual(loaded.tagsByCanvas, store.state.tagsByCanvas)
        XCTAssertEqual(loaded.tags.filter { $0.value.id == from.id || $0.value.id == into.id }.values.map(\.name), ["知识管理法"])
        XCTAssertEqual(loaded.tagsByCanvas[a], [into.id])
        XCTAssertEqual(loaded.tagsByCanvas[b], [into.id])

        // 撤销合并后的整库重建：所有画布恢复原标签引用与 from 标签行
        let owner = merged.changeSet.canvasID
        _ = try store.undo(owner, now: TestRig.t0.addingTimeInterval(3))
        let streamsUndone = [a: store.events(of: a), b: store.events(of: b)]
        try projection.rebuildAll(streamsUndone, skipping: [owner: [merged.changeSet.id]])
        loaded = try projection.loadState()
        XCTAssertEqual(loaded.tags[from.id]?.name, "方法论")
        XCTAssertEqual(loaded.tags[into.id]?.name, "知识管理法")
        XCTAssertEqual(loaded.tagsByCanvas[a], [from.id, into.id])
        XCTAssertEqual(loaded.tagsByCanvas[b], [from.id])
        XCTAssertEqual(loaded.tags, store.state.tags)
        XCTAssertEqual(loaded.tagsByCanvas, store.state.tagsByCanvas)
    }
}
