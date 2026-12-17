import XCTest
@testable import MangoYCore

/// P1.5 的三条验收：关掉重开原样回来 / 删 JSONL 能从库恢复 / 投影落后自动补差额。
/// 外加一条最容易被漏的：崩溃留下的半行不能拖垮整张画布。
@MainActor
final class PersistenceTests: XCTestCase {
    private var root: URL!
    private var config: PersistenceConfig!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("mangoy-persist-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        config = PersistenceConfig(
            logRoot: root.appendingPathComponent("store", isDirectory: true),
            databaseURL: root.appendingPathComponent("store/mangoy.db")
        )
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func openStore() throws -> CanvasStore {
        try CanvasStore.open(config)
    }

    /// 铺一张有块、有关系、有标签的画布
    private func seed(_ store: CanvasStore) throws -> (CanvasID, [BlockID]) {
        let canvas = try TestRig.canvas(store, title: "落盘画布")
        let a = try TestRig.block(
            store, canvas: canvas,
            frame: Frame(x: 100, y: 100, width: 320, height: 180), title: "甲", text: "第一块"
        )
        let b = try TestRig.block(
            store, canvas: canvas,
            frame: Frame(x: 600, y: 100, width: 320, height: 180), title: "乙", text: "第二块"
        )
        try store.apply(.addRelation(from: a, to: b, label: .supports, bidirectional: false), now: TestRig.t0)
        try store.apply(.setCanvasTags(canvas, ["方法论"]), now: TestRig.t0)
        return (canvas, [a, b])
    }

    // MARK: - 路径 0：正常重开

    func testReopenRestoresBlocksRelationsTagsAndUndo() throws {
        let first = try openStore()
        let (canvas, _) = try seed(first)
        let blocksBefore = first.blocks(in: canvas)
        let relationsBefore = first.relations(in: canvas)
        let tagsBefore = first.tags(of: canvas)

        let second = try openStore()
        XCTAssertEqual(second.blocks(in: canvas), blocksBefore)
        XCTAssertEqual(second.relations(in: canvas), relationsBefore)
        XCTAssertEqual(second.tags(of: canvas), tagsBefore)
        XCTAssertEqual(second.canvas(canvas)?.title, "落盘画布")
        XCTAssertTrue(second.bootIssues.isEmpty, "一切正常时不该报任何 issue，否则提示会变成噪音")

        // 撤销栈也要能接着用：重启后立刻 ⌘Z 应该撤掉最后一步（打标签）
        XCTAssertTrue(second.canUndo(canvas))
        try second.undo(canvas, now: TestRig.t0)
        XCTAssertTrue(second.tags(of: canvas).isEmpty, "重启后的撤销要撤的是重启前那一步")
    }

    func testUndoneContentStaysUndoneAfterRestart() throws {
        let first = try openStore()
        let (canvas, _) = try seed(first)
        let extra = try TestRig.block(first, canvas: canvas, frame: Frame(x: 100, y: 600, width: 300, height: 160), title: "临时")
        try first.undo(canvas, now: TestRig.t0)
        XCTAssertNil(first.block(extra), "撤销后内存里已经没了")

        let second = try openStore()
        XCTAssertNil(second.block(extra), "撤销过的块重启后不能诈尸")
        XCTAssertEqual(second.blocks(in: canvas).count, 2)
    }

    // MARK: - 路径 4：JSONL 没了，库还在

    func testMissingJSONLIsRebuiltFromProjectionAndReported() throws {
        let first = try openStore()
        let (canvas, _) = try seed(first)
        let blocksBefore = first.blocks(in: canvas)

        let log = EventLog(root: config.logRoot)
        try FileManager.default.removeItem(at: log.fileURL(canvas))
        XCTAssertFalse(FileManager.default.fileExists(atPath: log.fileURL(canvas).path))

        let second = try openStore()
        XCTAssertEqual(second.blocks(in: canvas), blocksBefore, "从索引恢复，不能丢块")
        XCTAssertEqual(second.relations(in: canvas).count, 1)
        XCTAssertTrue(
            second.bootIssues.contains(.recoveredFromProjection(canvas)),
            "恢复必须报出来——静默恢复等于静默丢数据的一半"
        )
        XCTAssertTrue(
            FileManager.default.fileExists(atPath: log.fileURL(canvas).path),
            "恢复时要顺手把事件流写回去，否则下次启动又是同一个洞"
        )

        // 恢复出来的流必须能继续追加、且再启动仍然一致
        try TestRig.block(second, canvas: canvas, frame: Frame(x: 900, y: 600, width: 300, height: 160), title: "恢复后新增")
        let third = try openStore()
        XCTAssertEqual(third.blocks(in: canvas).count, 3)
    }

    // MARK: - 路径 2：投影落后

    func testProjectionBehindIsReplayedAndReported() throws {
        let first = try openStore()
        let (canvas, _) = try seed(first)

        // 手动把索引的进度往回拨，模拟"上一条事件还没同步进库"就崩了
        let projection = try Projection(databaseURL: config.databaseURL)
        let events = first.events(of: canvas)
        let staleSeq = try XCTUnwrap(events.map(\.seq).sorted().dropLast(2).last)
        try projection.rebuild(canvas, from: events.filter { $0.seq <= staleSeq }, skipping: [])
        XCTAssertEqual(try projection.lastSeq(canvas), staleSeq)

        let second = try openStore()
        XCTAssertEqual(second.blocks(in: canvas).count, 2, "差额必须补齐")
        XCTAssertEqual(second.relations(in: canvas).count, 1)
        XCTAssertTrue(
            second.bootIssues.contains(.replayedDelta(canvas, from: staleSeq, to: events.last!.seq)),
            "补差额要报出来，否则用户永远不知道索引曾经落后"
        )
        XCTAssertEqual(try Projection(databaseURL: config.databaseURL).lastSeq(canvas), events.last!.seq)
    }

    func testUnknownCanvasInProjectionReplaysEverything() throws {
        let first = try openStore()
        let (canvas, _) = try seed(first)

        // 把库里这张画布整行删掉 → 变成"JSONL 有、SQLite 无"
        try Projection(databaseURL: config.databaseURL).forget(canvas)

        let second = try openStore()
        XCTAssertEqual(second.blocks(in: canvas).count, 2)
        XCTAssertTrue(second.bootIssues.contains(.replayedAll(canvas)))
    }

    // MARK: - 崩溃：最后一批写了一半

    func testHalfWrittenLastEventDoesNotLoseEarlierWork() throws {
        let first = try openStore()
        let (canvas, _) = try seed(first)
        let eventsBefore = first.events(of: canvas)

        // 模拟 kill -9 断在写 JSON 的中途
        let log = EventLog(root: config.logRoot)
        let handle = try FileHandle(forWritingTo: log.fileURL(canvas))
        try handle.seekToEnd()
        handle.write(Data("{\"seq\":\(eventsBefore.count + 1),\"ts\":\"2026-12-14T0".utf8))
        try handle.close()

        let second = try openStore()
        XCTAssertEqual(second.blocks(in: canvas).count, 2, "半条事件不能带走前面已经落盘的内容")
        XCTAssertTrue(second.bootIssues.contains(.skippedCorruptLines(canvas, count: 1)))
        XCTAssertEqual(second.events(of: canvas).count, eventsBefore.count, "半行不进内存事件流")

        // 半行之后的写入必须干净（append 补齐换行）
        try TestRig.block(second, canvas: canvas, frame: Frame(x: 500, y: 500, width: 300, height: 160), title: "崩溃后新增")
        let third = try openStore()
        XCTAssertEqual(third.blocks(in: canvas).count, 3)
    }

    // MARK: - 删除

    func testDeletingCanvasRemovesItsFilesSoItDoesNotComeBack() throws {
        let first = try openStore()
        let (canvas, _) = try seed(first)
        try first.apply(.deleteCanvas(canvas), now: TestRig.t0)
        XCTAssertTrue(first.canvases(includingArchived: true).isEmpty)

        let log = EventLog(root: config.logRoot)
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: log.fileURL(canvas).path),
            "删了画布还留着事件流，下次启动就会把它重放回来"
        )

        let second = try openStore()
        XCTAssertTrue(second.canvases(includingArchived: true).isEmpty, "删掉的画布不能自己回来")
    }

    // MARK: - 全局标签操作（P4 §7）

    func testTagMergeAndUndoSurviveReopen() throws {
        let first = try openStore()
        let a = try TestRig.canvas(first, title: "A")
        let b = try TestRig.canvas(first, title: "B")
        try first.apply(.setCanvasTags(a, ["方法论", "知识管理"]), now: TestRig.t0)
        try first.apply(.setCanvasTags(b, ["方法论"]), now: TestRig.t0)
        let from = try XCTUnwrap(first.tags(of: a).first(where: { $0.name == "方法论" }))
        let into = try XCTUnwrap(first.tags(of: a).first(where: { $0.name == "知识管理" }))
        let merged = try first.apply(.mergeTags(from: from.id, into: into.id), now: TestRig.t0)

        let second = try openStore()
        XCTAssertEqual(second.tags(of: a).map(\.name), ["知识管理"])
        XCTAssertEqual(second.tags(of: b).map(\.name), ["知识管理"])

        // 重启后继续 ⌘Z：合并被整库重放撤回，投影也一起还原
        let owner = merged.changeSet.canvasID
        try second.undo(owner, now: TestRig.t0)
        XCTAssertEqual(second.tags(of: a).map(\.name), ["方法论", "知识管理"])
        XCTAssertEqual(second.tags(of: b).map(\.name), ["方法论"])

        let third = try openStore()
        XCTAssertEqual(third.tags(of: a).map(\.name), ["方法论", "知识管理"])
        XCTAssertEqual(third.tags(of: b).map(\.name), ["方法论"], "重启后撤销的合并不能再合并回来")
    }

    // MARK: - P0-1：孤儿标签与同名重建

    func testDeletedCanvasTagLeavesNoOrphanAndSameNameTagSurvivesReopen() throws {
        let first = try openStore()
        let canvas = try TestRig.canvas(first, title: "待删")
        try first.apply(.setCanvasTags(canvas, ["方法论"]), now: TestRig.t0)
        try first.apply(.deleteCanvas(canvas), now: TestRig.t0)

        XCTAssertTrue(try Projection(databaseURL: config.databaseURL).loadState().tags.isEmpty,
                      "删画布后投影里不能留孤儿标签")

        let second = try openStore()
        XCTAssertTrue(second.state.tags.isEmpty, "内存标签库也不能留孤儿标签")
        let kept = try TestRig.canvas(second, title: "保留")
        try second.apply(.setCanvasTags(kept, ["方法论"]), now: TestRig.t0)

        let third = try openStore()
        XCTAssertEqual(third.tags(of: kept).map(\.name), ["方法论"], "同名重建的标签重启后必须还在")
        XCTAssertEqual(third.state.tags.values.map(\.name), ["方法论"])
    }

    func testUndoTagsThenRetagSameNameSurvivesReopen() throws {
        let first = try openStore()
        let canvas = try TestRig.canvas(first, title: "A")
        try first.apply(.setCanvasTags(canvas, ["方法论"]), now: TestRig.t0)
        try first.undo(canvas, now: TestRig.t0)
        XCTAssertTrue(try Projection(databaseURL: config.databaseURL).loadState().tags.isEmpty,
                      "撤销打标签后投影里不能留孤儿标签")

        let second = try openStore()
        try second.apply(.setCanvasTags(canvas, ["方法论"]), now: TestRig.t0)
        let third = try openStore()
        XCTAssertEqual(third.tags(of: canvas).map(\.name), ["方法论"], "撤销后重打同名标签，重启不能丢")
    }

    // MARK: - P1-2：seq 不按事件条数推算

    func testNextSeqUsesLastEventSeqAfterCorruptLine() throws {
        let first = try openStore()
        let canvas = try TestRig.canvas(first, title: "A")
        let block = try TestRig.block(first, canvas: canvas, title: "旧")

        // 中间一行坏掉，后面的 seq=4 仍在流里：按 count 算下一条会得到重复的 4
        let log = EventLog(root: config.logRoot)
        let handle = try FileHandle(forWritingTo: log.fileURL(canvas))
        try handle.seekToEnd()
        handle.write(Data("not-json\n".utf8))
        try handle.close()
        let jumped = Event(seq: 4, ts: TestRig.t0, cs: UUID(), origin: .human, op: .blockTitle(block, "改名"))
        try log.append([jumped], canvas: canvas)

        let second = try openStore()
        XCTAssertEqual(second.events(of: canvas).map(\.seq), [1, 2, 4], "坏行跳过但后面的 seq 4 要保留")
        try TestRig.block(second, canvas: canvas, frame: Frame(x: 500, y: 500, width: 300, height: 160), title: "新")
        let seqs = second.events(of: canvas).map(\.seq)
        XCTAssertEqual(seqs, [1, 2, 4, 5], "新事件 seq 要接在最后一个 seq 后面，不能重复 4")
        XCTAssertEqual(Set(seqs).count, seqs.count)
    }
}
