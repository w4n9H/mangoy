import XCTest
@testable import MangoYCore

/// P3 §4.2 画布级别名稳定：bN 随块第一次出现拿号，删除/撤销不回收；重开画布从事件流派生出同一张表。
@MainActor
final class CanvasAliasBookTests: XCTestCase {

    func testAliasIsStableAcrossAddDeleteAndUndo() throws {
        let store = TestRig.store()
        let canvas = try TestRig.canvas(store)
        let a = try TestRig.block(store, canvas: canvas, text: "甲")
        let b = try TestRig.block(store, canvas: canvas, text: "乙")
        let c = try TestRig.block(store, canvas: canvas, text: "丙")
        let d = try TestRig.block(store, canvas: canvas, text: "丁")

        var book = store.aliasBook(canvas)
        XCTAssertEqual([a, b, c, d].compactMap { book.alias(for: $0) }, ["b1", "b2", "b3", "b4"])

        // 删掉 b3：b4 还是 b4，号不回收，新块是 b5
        try store.apply(.deleteBlocks([c]), now: TestRig.t0)
        book = store.aliasBook(canvas)
        XCTAssertEqual(book.alias(for: d), "b4")
        XCTAssertEqual(book.alias(for: c), "b3", "删掉的号保留在表里，只是画布上没有这个块")
        let e = try TestRig.block(store, canvas: canvas, text: "戊")
        book = store.aliasBook(canvas)
        XCTAssertEqual(book.alias(for: e), "b5")

        // 撤销删 c、再撤销加 e：c 回来仍是 b3；之后的新块是 b6（b5 不回收）
        try store.undo(canvas, now: TestRig.t0)   // 撤 add e
        try store.undo(canvas, now: TestRig.t0)   // 撤 delete c
        XCTAssertNotNil(store.block(c))
        book = store.aliasBook(canvas)
        XCTAssertEqual(book.alias(for: c), "b3")
        let f = try TestRig.block(store, canvas: canvas, text: "己")
        XCTAssertEqual(store.aliasBook(canvas).alias(for: f), "b6")
    }

    func testAliasBookRebuiltAfterReopen() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("mangoy-alias-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let config = PersistenceConfig(
            logRoot: root.appendingPathComponent("store", isDirectory: true),
            databaseURL: root.appendingPathComponent("store/mangoy.db")
        )

        let first = try CanvasStore.open(config)
        let canvas = try TestRig.canvas(first)
        let a = try TestRig.block(first, canvas: canvas, text: "甲")
        let b = try TestRig.block(first, canvas: canvas, text: "乙")
        try first.apply(.deleteBlocks([a]), now: TestRig.t0)

        let reopened = try CanvasStore.open(config)
        let book = reopened.aliasBook(canvas)
        XCTAssertEqual(book.alias(for: b), "b2", "重开后编号不回到 b1")
        let c = try TestRig.block(reopened, canvas: canvas, text: "丙")
        XCTAssertEqual(reopened.aliasBook(canvas).alias(for: c), "b3")
    }

    func testAliasTableSyncHidesDeletedBlocksButKeepsNumbering() throws {
        let store = TestRig.store()
        let canvas = try TestRig.canvas(store)
        let a = try TestRig.block(store, canvas: canvas, text: "甲")
        let b = try TestRig.block(store, canvas: canvas, text: "乙")
        try store.apply(.deleteBlocks([a]), now: TestRig.t0)

        let table = CanvasAliasTable()
        table.sync(from: store.aliasBook(canvas), present: [b])
        XCTAssertNil(table.alias(for: a), "删掉的块不进本轮表 → 模型再引用它就是 unknown_block")
        XCTAssertEqual(table.alias(for: b), "b2")
        XCTAssertEqual(table.id(for: "b2"), b)
        XCTAssertNil(table.id(for: "b1"))

        // 本轮新加的块沿用画布级续号（b3），不是从 b1 重排
        let c = try TestRig.block(store, canvas: canvas, text: "丙")
        table.sync(from: store.aliasBook(canvas), present: [b, c])
        XCTAssertEqual(table.alias(for: c), "b3")
    }

    func testAliasBookIsScopedPerCanvas() throws {
        let store = TestRig.store()
        let one = try TestRig.canvas(store, title: "一")
        let two = try TestRig.canvas(store, title: "二")
        let a = try TestRig.block(store, canvas: one, text: "甲")
        let b = try TestRig.block(store, canvas: two, text: "乙")
        XCTAssertEqual(store.aliasBook(one).alias(for: a), "b1")
        XCTAssertEqual(store.aliasBook(two).alias(for: b), "b1", "每张画布各自从 b1 起")
    }
}
