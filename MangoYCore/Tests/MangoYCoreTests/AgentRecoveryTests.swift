import XCTest
@testable import MangoYCore

/// P3 §9 #6 崩溃恢复：start 无 finish 的五种收口（栈顶撤 / 无事件 / 非栈顶 / 半行 / 无事可做）。
@MainActor
final class AgentRecoveryTests: XCTestCase {
    private struct Rig {
        let root: URL
        let config: PersistenceConfig
        let trace: AgentTraceStore
    }

    private func rig() -> Rig {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("mangoy-recover-\(UUID().uuidString)", isDirectory: true)
        let config = PersistenceConfig(
            logRoot: root.appendingPathComponent("store", isDirectory: true),
            databaseURL: root.appendingPathComponent("store/mangoy.db")
        )
        return Rig(root: root, config: config, trace: AgentTraceStore(root: config.logRoot))
    }

    private func traceFile(_ rig: Rig, _ canvas: CanvasID) -> URL {
        rig.config.logRoot.appendingPathComponent("canvases/\(canvas)/agent-trace.jsonl")
    }

    private func rawLines(_ rig: Rig, _ canvas: CanvasID) throws -> [String] {
        let text = try String(contentsOf: traceFile(rig, canvas), encoding: .utf8)
        return text.split(whereSeparator: \.isNewline).map(String.init)
    }

    /// a. 栈顶 agent cs + start 无 finish → 自动撤回、合成 finish 落盘；再跑一次零变化。
    func testTopAgentChangeSetIsUndoneAndFinishSynthesizedOnce() throws {
        let rig = rig()
        defer { try? FileManager.default.removeItem(at: rig.root) }
        let turnID = UUID()
        let first = try CanvasStore.open(rig.config)
        let canvas = try TestRig.canvas(first)
        let a = try TestRig.block(first, canvas: canvas, text: "v0")
        try rig.trace.appendStart(TraceStart(runID: turnID, startedAt: TestRig.t0, input: "改短"), canvas: canvas)
        let result = try first.applyTurn(origin: .agent(session: turnID), intent: "编辑画布", now: TestRig.t0) { turn in
            try turn.updateText("v1", for: a)
        }
        let cs = result.changeSet.id
        // 模拟 kill -9：重开 store，再跑恢复
        let reopened = try CanvasStore.open(rig.config)
        XCTAssertEqual(reopened.block(a)?.text, "v1")

        let recovered = AgentRecovery.recover(store: reopened, traceStore: rig.trace, now: TestRig.t0.addingTimeInterval(5))
        XCTAssertEqual(recovered.count, 1)
        XCTAssertEqual(recovered[0].turnID, turnID)
        XCTAssertEqual(recovered[0].changeSetID, cs)
        XCTAssertEqual(recovered[0].action, .undone)
        XCTAssertEqual(reopened.block(a)?.text, "v0", "画布回到轮前")
        XCTAssertTrue(reopened.isUndone(cs, canvasID: canvas))

        let log = rig.trace.read(canvas)
        XCTAssertTrue(log.pendingStarts.isEmpty)
        XCTAssertEqual(log.runs.count, 1)
        XCTAssertEqual(log.runs[0].id, turnID)
        XCTAssertEqual(log.runs[0].outcome, .interrupted)
        XCTAssertEqual(log.runs[0].changeSetID, cs)
        XCTAssertEqual(log.runs[0].entries.last?.summary, "上次异常退出，这一轮的改动已撤回")
        XCTAssertEqual(log.runs[0].entries.last?.status, .failed)

        // 幂等：第二次启动零副作用（不追加行、不再撤）
        let linesBefore = try rawLines(rig, canvas).count
        let again = AgentRecovery.recover(store: reopened, traceStore: rig.trace, now: TestRig.t0.addingTimeInterval(9))
        XCTAssertTrue(again.isEmpty)
        XCTAssertEqual(try rawLines(rig, canvas).count, linesBefore)
        XCTAssertEqual(reopened.block(a)?.text, "v0")
    }

    /// b. 没写出任何画布事件 → 只补 finish，画布不动。
    func testStartWithoutCanvasEventsOnlyWritesFinish() throws {
        let rig = rig()
        defer { try? FileManager.default.removeItem(at: rig.root) }
        let turnID = UUID()
        let store = try CanvasStore.open(rig.config)
        let canvas = try TestRig.canvas(store)
        let a = try TestRig.block(store, canvas: canvas, text: "保持")
        try rig.trace.appendStart(TraceStart(runID: turnID, input: "只问了一句"), canvas: canvas)

        let recovered = AgentRecovery.recover(store: store, traceStore: rig.trace)
        XCTAssertEqual(recovered.map(\.action), [.finishOnly])
        XCTAssertNil(recovered[0].changeSetID)
        XCTAssertEqual(store.block(a)?.text, "保持")

        let log = rig.trace.read(canvas)
        XCTAssertTrue(log.pendingStarts.isEmpty)
        XCTAssertEqual(log.runs.count, 1)
        XCTAssertEqual(log.runs[0].outcome, .interrupted)
        XCTAssertNil(log.runs[0].changeSetID)
        XCTAssertEqual(log.runs[0].entries.last?.summary, "上次异常退出，没来得及改画布")
    }

    /// c. agent cs 不在撤销栈顶 → 不自动撤，finish 写明改动还在。
    func testNonTopAgentChangeSetIsLeftInPlace() throws {
        let rig = rig()
        defer { try? FileManager.default.removeItem(at: rig.root) }
        let turnID = UUID()
        let first = try CanvasStore.open(rig.config)
        let canvas = try TestRig.canvas(first)
        let a = try TestRig.block(first, canvas: canvas, text: "v0")
        try rig.trace.appendStart(TraceStart(runID: turnID, input: "改短"), canvas: canvas)
        let result = try first.applyTurn(origin: .agent(session: turnID), intent: "编辑画布", now: TestRig.t0) { turn in
            try turn.updateText("v1", for: a)
        }
        let cs = result.changeSet.id
        // 之后又有人类一步：agent cs 被压到栈中间
        try first.apply(.updateBlockText(a, "v2"), now: TestRig.t0)

        let reopened = try CanvasStore.open(rig.config)
        let recovered = AgentRecovery.recover(store: reopened, traceStore: rig.trace)
        XCTAssertEqual(recovered.map(\.action), [.leftInPlace])
        XCTAssertEqual(reopened.block(a)?.text, "v2", "不替人动别的步")
        XCTAssertFalse(reopened.isUndone(cs, canvasID: canvas))

        let run = try XCTUnwrap(rig.trace.read(canvas).runs.first)
        XCTAssertEqual(run.changeSetID, cs)
        XCTAssertEqual(run.outcome, .interrupted)
        XCTAssertEqual(run.entries.last?.summary, "上次异常退出，这一轮的改动还在，没有自动撤回")
    }

    /// d. finish 半行 + 之后有人类操作 → 半行跳过仍判 interrupted，但不自动撤；合成 finish 另起一行。
    func testHalfFinishLineAndLaterHumanStepIsNotUndone() throws {
        let rig = rig()
        defer { try? FileManager.default.removeItem(at: rig.root) }
        let turnID = UUID()
        let first = try CanvasStore.open(rig.config)
        let canvas = try TestRig.canvas(first)
        let a = try TestRig.block(first, canvas: canvas, text: "v0")
        try rig.trace.appendStart(TraceStart(runID: turnID, input: "改短"), canvas: canvas)
        let result = try first.applyTurn(origin: .agent(session: turnID), intent: "编辑画布", now: TestRig.t0) { turn in
            try turn.updateText("v1", for: a)
        }
        let cs = result.changeSet.id
        // 崩在 finish 写一半
        let handle = try FileHandle(forWritingTo: traceFile(rig, canvas))
        try handle.seekToEnd()
        try handle.write(contentsOf: Data("{\"kind\":\"finish\",\"id\":\"\(turnID.uuidString)\"".utf8))
        try handle.close()
        try first.apply(.updateBlockText(a, "v2"), now: TestRig.t0)

        let reopened = try CanvasStore.open(rig.config)
        XCTAssertEqual(rig.trace.read(canvas).pendingStarts.map(\.runID), [turnID])
        let recovered = AgentRecovery.recover(store: reopened, traceStore: rig.trace)
        XCTAssertEqual(recovered.map(\.action), [.leftInPlace])
        XCTAssertFalse(reopened.isUndone(cs, canvasID: canvas))
        XCTAssertEqual(reopened.block(a)?.text, "v2")

        let log = rig.trace.read(canvas)
        XCTAssertTrue(log.pendingStarts.isEmpty, "半行被跳过，新 finish 另起一行后收口")
        XCTAssertEqual(log.runs.count, 1)
        XCTAssertEqual(log.runs[0].changeSetID, cs)
        XCTAssertEqual(log.runs[0].outcome, .interrupted)
    }

    /// e. 没有 interrupted → 一条不写。
    func testNoPendingStartWritesNothing() throws {
        let rig = rig()
        defer { try? FileManager.default.removeItem(at: rig.root) }
        let store = try CanvasStore.open(rig.config)
        let canvas = try TestRig.canvas(store)
        let run = TraceRun(entries: [.input("好好结束"), .output("完成")], outcome: .done)
        try rig.trace.append(run, canvas: canvas)
        let linesBefore = try rawLines(rig, canvas)

        let recovered = AgentRecovery.recover(store: store, traceStore: rig.trace)
        XCTAssertTrue(recovered.isEmpty)
        XCTAssertEqual(try rawLines(rig, canvas), linesBefore)
    }
}
