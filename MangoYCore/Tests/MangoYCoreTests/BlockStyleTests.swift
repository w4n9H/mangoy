import XCTest
@testable import MangoYCore

/// P1.7 外观相关的契约：老事件流必须还能解开、样式必须进事件流、改样式一步撤销。
@MainActor
final class BlockStyleTests: XCTestCase {
    private var root: URL!
    private var projection: Projection!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("mangoy-style-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        projection = try Projection(databaseURL: root.appendingPathComponent("mangoy.db"))
    }

    override func tearDownWithError() throws {
        projection = nil
        try? FileManager.default.removeItem(at: root)
    }

    /// 真实磁盘上 P1.6 留下的那一行（`style` 键还不存在）。合成 Codable 会在这里直接失败，
    /// 而失败的样子是"打开旧画布白屏"——所以这条必须钉死。
    func testLegacyBlockAddEventWithoutStyleDecodesAsDefault() throws {
        let line = """
        {"payload":{"block":{"id":"49B3243B-EED9-4D67-B89B-5F4629649D6E","title":"问题","text":"正文","kind":"text","canvasID":"DA456F7B-6F79-4BE9-AACD-BC907A1471FE","frame":[160,160,460,200],"z":0}},"origin":"human","cs":"0382E16A-233A-45BE-9AA2-28E65A674E7E","seq":2,"op":"block.add","ts":"2026-12-14T03:06:51.271Z"}
        """
        let event = try EventCodec.decodeLine(line)
        guard case .blockAdd(let block, _) = event.op else {
            return XCTFail("应解成 block.add，实际 \(event.op)")
        }
        XCTAssertEqual(block.style, .default)
        XCTAssertEqual(block.title, "问题")
        XCTAssertEqual(block.z, 0)
    }

    /// 连 title / text / z 都缺的老行也得能解——同一个道理，别只兜 style 一个键。
    func testBlockDecodesWhenOptionalKeysAreAbsent() throws {
        let json = """
        {"id":"49B3243B-EED9-4D67-B89B-5F4629649D6E","canvasID":"DA456F7B-6F79-4BE9-AACD-BC907A1471FE","kind":"text","frame":[0,0,120,44]}
        """
        let block = try EventCodec.makeDecoder().decode(Block.self, from: Data(json.utf8))
        XCTAssertNil(block.title)
        XCTAssertEqual(block.text, "")
        XCTAssertEqual(block.z, 0)
        XCTAssertEqual(block.style, .default)
    }

    func testStyleFieldsRoundTripThroughJSONL() throws {
        let store = TestRig.store()
        let canvas = try TestRig.canvas(store)
        let id = try TestRig.block(store, canvas: canvas)
        let style = BlockStyle(shape: .note, tint: .rose, fontScale: .large, align: .trailing)
        try store.apply(.setBlockStyle(id, style), now: TestRig.t0)

        let line = try EventCodec.encodeLine(XCTUnwrap(store.events(of: canvas).last))
        let decoded = try EventCodec.decodeLine(line)
        guard case .blockStyle(let decodedID, let decodedStyle) = decoded.op else {
            return XCTFail("应解成 block.style，实际 \(decoded.op)")
        }
        XCTAssertEqual(decodedID, id)
        XCTAssertEqual(decodedStyle, style)
    }

    func testZUpdateRoundTripsThroughJSONL() throws {
        let store = TestRig.store()
        let canvas = try TestRig.canvas(store)
        let a = try TestRig.block(store, canvas: canvas)
        let b = try TestRig.block(store, canvas: canvas)
        try store.apply(.setZ([ZUpdate(id: a, z: 1), ZUpdate(id: b, z: 0)]), now: TestRig.t0)

        let line = try EventCodec.encodeLine(XCTUnwrap(store.events(of: canvas).last))
        let decoded = try EventCodec.decodeLine(line)
        guard case .blockZ(let updates) = decoded.op else {
            return XCTFail("应解成 block.z，实际 \(decoded.op)")
        }
        XCTAssertEqual(updates, [ZUpdate(id: a, z: 1), ZUpdate(id: b, z: 0)])
    }

    /// 一条命令 = 一条事件 = 一次撤销：改样式不许拆成四条逐字段事件。
    func testSetBlockStyleIsSingleChangeSetAndUndoRestoresIt() throws {
        let store = TestRig.store()
        let canvas = try TestRig.canvas(store)
        let id = try TestRig.block(store, canvas: canvas)
        let before = try XCTUnwrap(store.block(id)?.style)

        let result = try store.apply(
            .setBlockStyle(id, BlockStyle(shape: .quote, tint: .sage, fontScale: .small, align: .center)),
            now: TestRig.t0
        )
        XCTAssertEqual(result.changeSet.events.count, 1)
        XCTAssertEqual(store.block(id)?.style.tint, .sage)

        try store.undo(canvas, now: TestRig.t0)
        XCTAssertEqual(store.block(id)?.style, before)
    }

    /// 前移/后移要换两块的 z，必须是一条 ChangeSet——撤一次要能把两块都还原。
    func testSetZSwapsTwoBlocksAndUndoRestoresBoth() throws {
        let store = TestRig.store()
        let canvas = try TestRig.canvas(store)
        let a = try TestRig.block(store, canvas: canvas, frame: Frame(x: 100, y: 100, width: 320, height: 180))
        let b = try TestRig.block(store, canvas: canvas, frame: Frame(x: 500, y: 100, width: 320, height: 180))
        let zA = try XCTUnwrap(store.block(a)?.z)
        let zB = try XCTUnwrap(store.block(b)?.z)
        XCTAssertLessThan(zA, zB, "后建的块应该在上面")

        let result = try store.apply(.setZ([ZUpdate(id: a, z: zB), ZUpdate(id: b, z: zA)]), now: TestRig.t0)
        XCTAssertEqual(result.changeSet.events.count, 1)
        XCTAssertEqual(store.blocks(in: canvas).map(\.id), [b, a], "z 换过之后绘制顺序也要换")

        try store.undo(canvas, now: TestRig.t0)
        XCTAssertEqual(store.block(a)?.z, zA)
        XCTAssertEqual(store.block(b)?.z, zB)
        XCTAssertEqual(store.blocks(in: canvas).map(\.id), [a, b])
    }

    func testSetZRejectsBlocksFromDifferentCanvas() throws {
        let store = TestRig.store()
        let canvas1 = try TestRig.canvas(store, title: "一")
        let canvas2 = try TestRig.canvas(store, title: "二")
        let a = try TestRig.block(store, canvas: canvas1)
        let b = try TestRig.block(store, canvas: canvas2)

        XCTAssertThrowsError(try store.apply(.setZ([ZUpdate(id: a, z: 1), ZUpdate(id: b, z: 2)]), now: TestRig.t0)) { error in
            XCTAssertEqual(error as? CommandError, .blocksFromDifferentCanvas)
        }
    }

    func testProjectionPersistsStyleAndZ() throws {
        let store = TestRig.store()
        let canvas = try TestRig.canvas(store)
        let a = try TestRig.block(store, canvas: canvas)
        let b = try TestRig.block(store, canvas: canvas)
        let style = BlockStyle(shape: .code, tint: .graphite, fontScale: .small, align: .leading)
        try store.apply(.setBlockStyle(a, style), now: TestRig.t0)
        try store.apply(.setZ([ZUpdate(id: a, z: 7)]), now: TestRig.t0)

        try projection.apply(store.events(of: canvas), canvas: canvas)
        let loaded = try projection.loadState()
        XCTAssertEqual(loaded.blocks[a]?.style, style)
        XCTAssertEqual(loaded.blocks[a]?.z, 7)
        XCTAssertEqual(loaded.blocks[b]?.style, .default)
        XCTAssertEqual(loaded.blocks, store.state.blocks)
    }

    /// 真·老库：P1.7 之前建的 `mangoy.db` 里 blocks 表**没有这四列**，
    /// 而 `CREATE TABLE IF NOT EXISTS` 对已存在的表一列都不补 → 必须有 ALTER 兜底，
    /// 否则升级后第一次启动就直接 "no such column: shape"。
    func testMigratesPreStyleDatabaseInPlace() throws {
        let url = root.appendingPathComponent("legacy.db")
        let canvasID = CanvasID()
        let blockID = BlockID()
        do {
            let old = try SQLiteBox(path: url.path)
            try old.execute("""
            CREATE TABLE canvases(
                id TEXT PRIMARY KEY, title TEXT NOT NULL, w REAL NOT NULL, h REAL NOT NULL,
                created_at REAL NOT NULL, updated_at REAL NOT NULL,
                archived INTEGER NOT NULL DEFAULT 0, last_seq INTEGER NOT NULL DEFAULT 0
            );
            CREATE TABLE blocks(
                id TEXT PRIMARY KEY, canvas_id TEXT NOT NULL, kind TEXT NOT NULL,
                x REAL NOT NULL, y REAL NOT NULL, w REAL NOT NULL, h REAL NOT NULL,
                title TEXT, text TEXT NOT NULL DEFAULT '', source_id TEXT, group_id TEXT,
                z INTEGER NOT NULL DEFAULT 0
            );
            """)
            try old.run(
                "INSERT INTO canvases(id, title, w, h, created_at, updated_at) VALUES(?, '老画布', 2400, 1600, 0, 0);",
                [.text(canvasID.raw.uuidString)]
            )
            try old.run(
                """
                INSERT INTO blocks(id, canvas_id, kind, x, y, w, h, title, text, z)
                VALUES(?, ?, 'text', 100, 100, 320, 180, '老块', '正文', 3);
                """,
                [.text(blockID.raw.uuidString), .text(canvasID.raw.uuidString)]
            )
        }

        let upgraded = try Projection(databaseURL: url)
        let loaded = try upgraded.loadState()
        XCTAssertEqual(loaded.blocks[blockID]?.text, "正文")
        XCTAssertEqual(loaded.blocks[blockID]?.z, 3)
        XCTAssertEqual(loaded.blocks[blockID]?.style, .default, "补列后旧行取默认值，不该报错也不该丢")
    }
}
