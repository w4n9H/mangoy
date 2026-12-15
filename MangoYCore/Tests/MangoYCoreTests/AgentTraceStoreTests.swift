import XCTest
@testable import MangoYCore

/// 画布级 Agent 历史：按画布隔离、只追加、坏行跳过、重开能读到输入行。
final class AgentTraceStoreTests: XCTestCase {
    private func tempRoot() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("mangoy-trace-\(UUID().uuidString)")
    }

    func testAppendThenLoadKeepsOrderAndEntries() throws {
        let root = tempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = AgentTraceStore(root: root)
        let canvas = CanvasID()

        let first = TraceRun(startedAt: Date(timeIntervalSince1970: 100), seconds: 3, entries: [
            .input("把 b2 改短"),
            .thinking("先看看 b2 写了什么"),
            .tool("canvas.update_text", summary: "b2 · 12 字", detail: "b2 现在高 75", seconds: 0.4),
            .output("改短了 b2"),
        ])
        let second = TraceRun(startedAt: Date(timeIntervalSince1970: 200), seconds: 2, entries: [
            .input("加一条延伸线"), .output("好了"),
        ])
        try store.append(first, canvas: canvas)
        try store.append(second, canvas: canvas)

        let loaded = store.runs(for: canvas)
        XCTAssertEqual(loaded.map(\.id), [first.id, second.id])
        XCTAssertEqual(loaded[0].entries, first.entries)
        XCTAssertEqual(loaded[0].entries.first?.kind, .input)
        XCTAssertEqual(loaded[0].entries.first?.summary, "把 b2 改短")
        XCTAssertEqual(loaded[1].entries.first?.summary, "加一条延伸线")
    }

    func testRunsAreScopedPerCanvas() throws {
        let root = tempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = AgentTraceStore(root: root)
        let a = CanvasID()
        let b = CanvasID()
        try store.append(TraceRun(entries: [.input("A 的历史")]), canvas: a)

        XCTAssertEqual(store.runs(for: a).count, 1)
        XCTAssertTrue(store.runs(for: b).isEmpty, "另一张画布不能串味")
    }

    func testCorruptLineIsSkippedNotFatal() throws {
        let root = tempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = AgentTraceStore(root: root)
        let canvas = CanvasID()
        try store.append(TraceRun(entries: [.input("第一条")]), canvas: canvas)

        let file = root.appendingPathComponent("canvases/\(canvas)/agent-trace.jsonl")
        let half = "{\"id\":\"x\",\"entries\":["
        let handle = try FileHandle(forWritingTo: file)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data((half + "\n").utf8))
        try handle.close()

        let loaded = store.runs(for: canvas)
        XCTAssertEqual(loaded.count, 1, "坏行跳过，好的那条还在")
        XCTAssertEqual(loaded.first?.entries.first?.summary, "第一条")
    }

    func testMissingCanvasReturnsEmpty() {
        let store = AgentTraceStore(root: tempRoot())
        XCTAssertTrue(store.runs(for: CanvasID()).isEmpty)
    }
}
