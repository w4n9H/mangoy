import XCTest
@testable import MangoYCore

@MainActor
final class ProjectionTests: XCTestCase {
    private var root: URL!
    private var projection: Projection!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("mangoy-proj-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        projection = try Projection(databaseURL: root.appendingPathComponent("mangoy.db"))
    }

    override func tearDownWithError() throws {
        projection = nil
        try? FileManager.default.removeItem(at: root)
    }

    /// 走命令层铺场，再把手写事件流灌进投影——投影只能靠事件活，不能靠命令。
    private func seeded() throws -> (store: CanvasStore, canvas: CanvasID, events: [Event]) {
        let store = TestRig.store()
        let canvas = try TestRig.canvas(store)
        let a = try TestRig.block(store, canvas: canvas, frame: Frame(x: 100, y: 100, width: 320, height: 180), title: "A")
        let b = try TestRig.block(store, canvas: canvas, frame: Frame(x: 500, y: 100, width: 320, height: 180), title: "B")
        try store.apply(.addRelation(from: a, to: b, label: .cites, bidirectional: true), now: TestRig.t0)
        try store.apply(.setCanvasTags(canvas, ["方法论", "知识管理"]), now: TestRig.t0)
        return (store, canvas, store.events(of: canvas))
    }

    func testProjectionRoundTripsToMemoryState() throws {
        let (store, canvas, events) = try seeded()
        try projection.apply(events, canvas: canvas)

        let loaded = try projection.loadState()
        XCTAssertEqual(loaded.canvases, store.state.canvases)
        XCTAssertEqual(loaded.blocks, store.state.blocks)
        XCTAssertEqual(loaded.relations, store.state.relations)
        XCTAssertEqual(loaded.tags, store.state.tags)
        XCTAssertEqual(loaded.tagsByCanvas, store.state.tagsByCanvas)
        XCTAssertEqual(loaded.lastSeqByCanvas[canvas], events.last?.seq)
    }

    /// 重建幂等：同一批事件再灌一次，结果必须一模一样（P1 §6 明写要测这条）。
    func testReplayingSameEventsIsIdempotent() throws {
        let (store, canvas, events) = try seeded()
        try projection.apply(events, canvas: canvas)
        let once = try projection.loadState()

        try projection.apply(events, canvas: canvas)
        let twice = try projection.loadState()

        XCTAssertEqual(once.blocks, twice.blocks)
        XCTAssertEqual(once.relations, twice.relations)
        XCTAssertEqual(once.tagsByCanvas, twice.tagsByCanvas)
        XCTAssertEqual(twice.blocks, store.state.blocks, "重复重放不该把块写成两份也不同")
    }

    func testRebuildSkipsUndoneChangeSet() throws {
        let (store, canvas, events) = try seeded()
        let addBlock = try store.apply(
            .addBlock(canvas: canvas, kind: .text, frame: Frame(x: 900, y: 600, width: 300, height: 160), title: "会被撤销", text: "", source: nil),
            now: TestRig.t0
        )
        let undoResult = try XCTUnwrap(try store.undo(canvas, now: TestRig.t0))
        let all = store.events(of: canvas)
        XCTAssertEqual(all.count, events.count + 2, "新块一条 + undo 一条")

        var skipped: Set<UUID> = []
        skipped.insert(addBlock.changeSet.id)
        try projection.rebuild(canvas, from: all, skipping: skipped)

        let loaded = try projection.loadState()
        XCTAssertNil(loaded.blocks.values.first { $0.title == "会被撤销" }, "被撤销的块不能留在投影里")
        XCTAssertEqual(loaded.blocks.count, store.state.blocks.count)
        XCTAssertEqual(loaded.lastSeqByCanvas[canvas], undoResult.changeSet.events.last?.seq, "last_seq 要算上 undo 那条，否则每次启动都以为落后")
    }

    func testDeletingBlockAlsoDropsRelations() throws {
        let (_, canvas, events) = try seeded()
        try projection.apply(events, canvas: canvas)
        XCTAssertEqual(try projection.loadState().relations.count, 1)

        let blocks = try projection.loadState().blocks.values.sorted { $0.frame.x < $1.frame.x }
        let victim = try XCTUnwrap(blocks.first)
        let event = Event(seq: 99, ts: TestRig.t0, cs: UUID(), origin: .human, op: .blockDelete([victim.id]))
        try projection.apply([event], canvas: canvas)

        let loaded = try projection.loadState()
        XCTAssertEqual(loaded.blocks.count, 1)
        XCTAssertTrue(loaded.relations.isEmpty, "块删了，连着它的关系不能留着悬空")
    }

    func testForgetDropsEverythingOfOneCanvas() throws {
        let (_, canvas, events) = try seeded()
        try projection.apply(events, canvas: canvas)
        try projection.forget(canvas)

        let loaded = try projection.loadState()
        XCTAssertTrue(loaded.canvases.isEmpty)
        XCTAssertTrue(loaded.blocks.isEmpty)
        XCTAssertFalse(try projection.hasCanvas(canvas))
    }

    func testAppStateKeyValueWorks() throws {
        XCTAssertNil(try projection.state("lastCanvas"))
        try projection.setState("lastCanvas", "abc")
        XCTAssertEqual(try projection.state("lastCanvas"), "abc")
        try projection.setState("lastCanvas", "def")
        XCTAssertEqual(try projection.state("lastCanvas"), "def")
    }
}
