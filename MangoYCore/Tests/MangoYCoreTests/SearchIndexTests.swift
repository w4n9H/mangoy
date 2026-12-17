import XCTest
@testable import MangoYCore

/// P4 §4.1 / §9.1 #1–#3、#7：切词口径、索引增量与重建、范围过滤、无结果、索引异常恢复。
@MainActor
final class SearchIndexTests: XCTestCase {
    private struct Rig {
        let root: URL
        let config: PersistenceConfig
    }

    private func rig() -> Rig {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("mangoy-search-\(UUID().uuidString)", isDirectory: true)
        let config = PersistenceConfig(
            logRoot: root.appendingPathComponent("store", isDirectory: true),
            databaseURL: root.appendingPathComponent("store/mangoy.db")
        )
        return Rig(root: root, config: config)
    }

    // MARK: - #2 切词口径

    func testTokenizerCutsChineseBigramsAndKeepsLatinWords() {
        XCTAssertEqual(SearchTokenizer.tokens("证据回链"), ["证据", "据回", "回链"])
        XCTAssertEqual(SearchTokenizer.tokens("好"), ["好"], "孤立单字保留单字 token")
        XCTAssertEqual(SearchTokenizer.tokens("AI 时代"), ["ai", "时代"])
        XCTAssertEqual(SearchTokenizer.tokens("ＡＢＣ"), ["abc"], "全角字母折半角并小写")
        XCTAssertEqual(SearchTokenizer.tokens("，证据。回链！"), ["证据", "回链"], "标点断段，不产生跨段 bigram")
        XCTAssertEqual(SearchTokenizer.tokens("   ,。 "), [])
        XCTAssertEqual(SearchTokenizer.indexString("Hello, 世界"), "hello 世界")
        XCTAssertTrue(SearchTokenizer.isShortQuery("证"))
        XCTAssertTrue(SearchTokenizer.isShortQuery("a"))
        XCTAssertFalse(SearchTokenizer.isShortQuery("证据"))
        XCTAssertFalse(SearchTokenizer.isShortQuery("AI"))
    }

    // MARK: - #1 索引建/增量

    func testIndexBuildsAndFollowsIncrementalWrites() throws {
        let rig = rig()
        defer { try? FileManager.default.removeItem(at: rig.root) }
        let store = try CanvasStore.open(rig.config)
        let canvas = try TestRig.canvas(store)
        let a = try TestRig.block(store, canvas: canvas, text: "证据回链必须可追溯")
        let b = try TestRig.block(store, canvas: canvas, text: "今天的天气不错")
        let projection = try Projection(databaseURL: rig.config.databaseURL)

        let status = try SearchIndex.prepare(projection: projection)
        XCTAssertEqual(status, .ready)

        let hit = try XCTUnwrap(SearchIndex.search("回链", in: projection).first)
        XCTAssertEqual(hit.block, a)
        XCTAssertEqual(hit.canvas, canvas)
        XCTAssertNotNil(hit.range, "中文二字词命中要给出原文位置")
        XCTAssertEqual(SearchIndex.search("天气", in: projection).map(\.block), [b])
        XCTAssertEqual(SearchIndex.search("证", in: projection).map(\.block), [a], "单字走 LIKE 回退也能命中")

        // 改正文：旧词搜不到、新词搜到
        try store.apply(.updateBlockText(a, "证据要能追溯"), now: TestRig.t0)
        XCTAssertTrue(SearchIndex.search("回链", in: projection).isEmpty)
        XCTAssertEqual(SearchIndex.search("追溯", in: projection).map(\.block), [a])

        // 删块：无命中；撤销后又能搜到
        try store.apply(.deleteBlocks([a]), now: TestRig.t0)
        XCTAssertTrue(SearchIndex.search("追溯", in: projection).isEmpty)
        try store.undo(canvas, now: TestRig.t0)
        XCTAssertEqual(SearchIndex.search("追溯", in: projection).map(\.block), [a])
    }

    // MARK: - #3 范围与无结果

    func testScopeArchivedTagCanvasNoResultAndLimit() throws {
        let rig = rig()
        defer { try? FileManager.default.removeItem(at: rig.root) }
        let store = try CanvasStore.open(rig.config)
        let active = try TestRig.canvas(store, title: "在用")
        let stored = try TestRig.canvas(store, title: "归档")
        let hit = try TestRig.block(store, canvas: active, text: "回链要能点回来源块")
        let hidden = try TestRig.block(store, canvas: stored, text: "归档里的回链原则")
        _ = try TestRig.block(store, canvas: active, text: "回链第二条")
        _ = try TestRig.block(store, canvas: active, text: "回链第三条")
        _ = try TestRig.block(store, canvas: active, text: "回链第四条")
        try store.apply(.setCanvasTags(active, ["方法"]), now: TestRig.t0)
        try store.apply(.setCanvasTags(stored, ["旧稿"]), now: TestRig.t0)
        try store.apply(.archiveCanvas(stored, true), now: TestRig.t0)
        let method = try XCTUnwrap(store.tags(of: active).first { $0.name == "方法" })
        let old = try XCTUnwrap(store.tags(of: stored).first { $0.name == "旧稿" })

        let projection = try Projection(databaseURL: rig.config.databaseURL)
        XCTAssertEqual(try SearchIndex.prepare(projection: projection), .ready)

        // 默认排除归档
        let defaultHits = SearchIndex.search("回链", in: projection)
        XCTAssertEqual(defaultHits.count, 4)
        XCTAssertFalse(defaultHits.contains { $0.block == hidden })

        // 含归档
        let all = SearchIndex.search("回链", scope: SearchScope(includeArchived: true), limit: 50, in: projection)
        XCTAssertEqual(all.count, 5)
        XCTAssertTrue(all.contains { $0.block == hidden })
        XCTAssertTrue(all.contains { $0.block == hit })

        // 标签过滤
        let byTag = SearchIndex.search("回链", scope: SearchScope(tag: method.id), in: projection)
        XCTAssertEqual(byTag.count, 4)
        let archivedTag = SearchIndex.search("回链", scope: SearchScope(includeArchived: true, tag: old.id), in: projection)
        XCTAssertEqual(archivedTag.map(\.block), [hidden])
        XCTAssertTrue(SearchIndex.search("回链", scope: SearchScope(tag: old.id), in: projection).isEmpty)

        // 单画布过滤
        let byCanvas = SearchIndex.search("回链", scope: SearchScope(canvas: stored), in: projection)
        XCTAssertTrue(byCanvas.isEmpty, "归档画布不在默认范围，即使指定了 canvas 也不行")

        // limit 截断 + count 总数
        XCTAssertEqual(SearchIndex.search("回链", limit: 2, in: projection).count, 2)
        XCTAssertEqual(SearchIndex.count("回链", in: projection), 4)

        // 无结果：返回空，不兜底
        XCTAssertTrue(SearchIndex.search("量子纠缠", in: projection).isEmpty)
        XCTAssertEqual(SearchIndex.count("量子纠缠", in: projection), 0)
    }

    // MARK: - 拉丁词前缀匹配

    func testLatinQueryMatchesLongerWordByPrefix() throws {
        let rig = rig()
        defer { try? FileManager.default.removeItem(at: rig.root) }
        let store = try CanvasStore.open(rig.config)
        let canvas = try TestRig.canvas(store, title: "模型对比")
        let a = try TestRig.block(store, canvas: canvas, text: "DeepSeek-V4 预览版把成本打下来")
        _ = try TestRig.block(store, canvas: canvas, text: "开源的 Qwen 与 Llama 对比")
        let projection = try Projection(databaseURL: rig.config.databaseURL)
        XCTAssertEqual(try SearchIndex.prepare(projection: projection), .ready)

        // 只打词前缀也能命中整词（deep → DeepSeek）
        XCTAssertEqual(SearchIndex.search("deep", in: projection).map(\.block), [a])
        XCTAssertEqual(SearchIndex.count("deep", in: projection), 1)
        XCTAssertNotNil(SearchIndex.search("deep", in: projection).first?.range, "前缀命中也要能标出原文位置")
        // 大小写/全角照常归一化
        XCTAssertEqual(SearchIndex.search("DEEP", in: projection).map(\.block), [a])
        XCTAssertEqual(SearchIndex.search("ｄｅｅｐ", in: projection).map(\.block), [a])
        // 中文 bigram 不受前缀影响仍是精确匹配
        XCTAssertTrue(SearchIndex.search("深寻", in: projection).isEmpty)
        XCTAssertEqual(SearchIndex.search("预览", in: projection).map(\.block), [a])
        // RAG 召回同样能前缀命中
        let recalled = SearchIndex.recall("deep", allowedCanvasIDs: nil, limit: 10, in: projection)
        XCTAssertTrue(recalled.contains { $0.block == a })
    }

    // MARK: - #7 索引异常

    func testPrepareRebuildsOnVersionMismatchAndRecoversAfterDrop() throws {
        let rig = rig()
        defer { try? FileManager.default.removeItem(at: rig.root) }
        let store = try CanvasStore.open(rig.config)
        let canvas = try TestRig.canvas(store)
        let a = try TestRig.block(store, canvas: canvas, text: "索引损坏也要能搜回来")
        let projection = try Projection(databaseURL: rig.config.databaseURL)
        XCTAssertEqual(try SearchIndex.prepare(projection: projection), .ready)
        XCTAssertEqual(SearchIndex.search("损坏", in: projection).map(\.block), [a])

        // 版本改旧 + 索引行被清 → prepare 自动全量重建
        do {
            let raw = try SQLiteBox(path: rig.config.databaseURL.path)
            try raw.run("UPDATE search_meta SET value = '0' WHERE key = 'index_version';")
            try raw.run("DELETE FROM blocks_fts;")
        }
        XCTAssertEqual(SearchIndex.search("损坏", in: projection), [], "版本没对齐之前索引是空的")
        XCTAssertEqual(try SearchIndex.prepare(projection: projection), .ready)
        XCTAssertEqual(SearchIndex.search("损坏", in: projection).map(\.block), [a])

        // 虚拟表被删 → 只报 broken，不挡启动；rebuild 后恢复
        do {
            let raw = try SQLiteBox(path: rig.config.databaseURL.path)
            try raw.execute("DROP TABLE blocks_fts;")
        }
        guard case .broken(let reason) = try SearchIndex.prepare(projection: projection) else {
            return XCTFail("索引缺失应报 broken")
        }
        XCTAssertFalse(reason.isEmpty)
        XCTAssertTrue(SearchIndex.search("损坏", in: projection).isEmpty)
        try SearchIndex.rebuild(projection: projection)
        XCTAssertEqual(try SearchIndex.prepare(projection: projection), .ready)
        XCTAssertEqual(SearchIndex.search("损坏", in: projection).map(\.block), [a])
    }
}
