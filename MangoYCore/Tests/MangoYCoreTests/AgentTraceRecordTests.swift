import XCTest
@testable import MangoYCore

/// P3 §3 会话记录 v2：start/finish 两段信封、outcome/changeSetID 往返、旧裸行兼容、未收尾 → interrupted。
final class AgentTraceRecordTests: XCTestCase {
    private func tempRoot() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("mangoy-trace2-\(UUID().uuidString)")
    }

    private func traceFile(_ root: URL, _ canvas: CanvasID) -> URL {
        root.appendingPathComponent("canvases/\(canvas)/agent-trace.jsonl")
    }

    private func rawLines(_ root: URL, _ canvas: CanvasID) throws -> [String] {
        let text = try String(contentsOf: traceFile(root, canvas), encoding: .utf8)
        return text.split(whereSeparator: \.isNewline).map(String.init)
    }

    func testStartAndFinishPairRoundTripsWithMetadata() throws {
        let root = tempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = AgentTraceStore(root: root)
        let canvas = CanvasID()
        let turnID = UUID()
        let cs = UUID()
        let start = TraceStart(runID: turnID, startedAt: Date(timeIntervalSince1970: 500), input: "把 b2 改短")
        let run = TraceRun(id: turnID, startedAt: start.startedAt, seconds: 12.5,
                           entries: [.input("把 b2 改短"), .tool("read", summary: "a.md", status: .ok),
                                     .output("它想先确认：指哪块？")],
                           changeSetID: cs, outcome: .asked, question: "指哪块？", model: "deepseek-flash")
        try store.appendStart(start, canvas: canvas)
        try store.append(run, canvas: canvas)

        let log = store.read(canvas)
        XCTAssertEqual(log.runs.count, 1)
        XCTAssertTrue(log.pendingStarts.isEmpty)
        let got = log.runs[0]
        XCTAssertEqual(got.id, turnID)
        XCTAssertEqual(got.changeSetID, cs)
        XCTAssertEqual(got.outcome, .asked)
        XCTAssertEqual(got.question, "指哪块？")
        XCTAssertEqual(got.model, "deepseek-flash")
        XCTAssertEqual(got.entries, run.entries)

        let lines = try rawLines(root, canvas)
        XCTAssertEqual(lines.count, 2, "start 一行、finish 一行")
        XCTAssertTrue(lines[0].contains("\"kind\":\"start\""))
        XCTAssertTrue(lines[1].contains("\"kind\":\"finish\""))
    }

    func testStartWithoutFinishBecomesInterrupted() throws {
        let root = tempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = AgentTraceStore(root: root)
        let canvas = CanvasID()
        let turnID = UUID()
        try store.appendStart(TraceStart(runID: turnID, input: "改短 b2"), canvas: canvas)

        let log = store.read(canvas)
        XCTAssertEqual(log.pendingStarts.map(\.runID), [turnID])
        XCTAssertEqual(log.runs.count, 1)
        let run = log.runs[0]
        XCTAssertEqual(run.id, turnID)
        XCTAssertEqual(run.outcome, .interrupted)
        XCTAssertEqual(run.entries.first?.kind, .input)
        XCTAssertEqual(run.entries.first?.summary, "改短 b2")
        XCTAssertEqual(run.entries.last?.status, .failed)
        XCTAssertNil(run.changeSetID)
    }

    func testLegacyBareRunWithoutKindStillReads() throws {
        let root = tempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = AgentTraceStore(root: root)
        let canvas = CanvasID()
        let legacy = TraceRun(startedAt: Date(timeIntervalSince1970: 100), seconds: 3,
                              entries: [.input("旧版的一轮"), .output("好了")])
        let encoder = JSONEncoder()
        let data = try encoder.encode(legacy)
        // 模拟 P2a 落盘的裸行：没有 kind，也没有 outcome / changeSetID / question / model
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        for key in ["kind", "outcome", "changeSetID", "question", "model"] { object.removeValue(forKey: key) }
        let line = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
        let file = traceFile(root, canvas)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try (line + Data([0x0A])).write(to: file)

        let log = store.read(canvas)
        XCTAssertEqual(log.runs.count, 1)
        XCTAssertEqual(log.runs[0].id, legacy.id)
        XCTAssertEqual(log.runs[0].outcome, .done, "旧行缺省视为完成")
        XCTAssertNil(log.runs[0].changeSetID)
        XCTAssertEqual(log.runs[0].entries.first?.summary, "旧版的一轮")
        XCTAssertTrue(log.pendingStarts.isEmpty)
    }

    func testCorruptFinishLineLeavesStartPendingAndSkipped() throws {
        let root = tempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = AgentTraceStore(root: root)
        let canvas = CanvasID()
        try store.appendStart(TraceStart(input: "半路崩了"), canvas: canvas)
        let file = traceFile(root, canvas)
        let handle = try FileHandle(forWritingTo: file)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data("{\"kind\":\"finish\",\"id\":\"".utf8))
        try handle.close()

        let log = store.read(canvas)
        XCTAssertEqual(log.pendingStarts.count, 1)
        XCTAssertEqual(log.runs.count, 1)
        XCTAssertEqual(log.runs[0].outcome, .interrupted)
        XCTAssertEqual(log.runs[0].entries.first?.summary, "半路崩了")
    }

    func testFinishWithoutStartIsStandaloneRun() throws {
        let root = tempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = AgentTraceStore(root: root)
        let canvas = CanvasID()
        let run = TraceRun(entries: [.input("孤儿收尾"), .output("完成")], outcome: .done)
        // 直接走 append 再手工抹掉 start（此处没有 start，就是 finish 单独一行）
        try store.append(run, canvas: canvas)
        let log = store.read(canvas)
        XCTAssertEqual(log.runs.map(\.id), [run.id])
        XCTAssertTrue(log.pendingStarts.isEmpty)
    }

    func testOutcomeLabels() {
        XCTAssertNil(TurnOutcome.done.label)
        XCTAssertEqual(TurnOutcome.asked.label, "问到一半")
        XCTAssertEqual(TurnOutcome.overBudget.label, "到上限")
        XCTAssertEqual(TurnOutcome.failed.label, "失败")
        XCTAssertEqual(TurnOutcome.cancelled.label, "已取消")
        XCTAssertEqual(TurnOutcome.interrupted.label, "异常退出")
    }
}
