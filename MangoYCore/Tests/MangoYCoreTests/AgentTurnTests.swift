import XCTest
@testable import MangoYCore

/// 右栏对话轮切分：input 开一轮，thinking/tool 归 steps，output 归 outputs。
final class AgentTurnTests: XCTestCase {
    func testInputStartsNewTurnAndGroupsStepsAndOutput() {
        let entries: [TraceEntry] = [
            .input("把 b2 改短"),
            .thinking("先看原文"),
            .tool("read", summary: "a.md", status: .ok, seconds: 0.392),
            .output("改好了"),
            .input("再加一条延伸"),
            .output("加上了")
        ]
        let turns = AgentTurn.turns(from: entries)
        XCTAssertEqual(turns.count, 2)
        XCTAssertEqual(turns[0].input?.summary, "把 b2 改短")
        XCTAssertEqual(turns[0].steps.map(\.kind), [.thinking, .tool])
        XCTAssertEqual(turns[0].outputs.map(\.summary), ["改好了"])
        XCTAssertEqual(turns[0].id, entries[0].id)
        XCTAssertEqual(turns[1].input?.summary, "再加一条延伸")
        XCTAssertTrue(turns[1].steps.isEmpty)
        XCTAssertEqual(turns[1].outputs.map(\.summary), ["加上了"])
        XCTAssertEqual(turns[1].id, entries[4].id)
    }

    func testEntriesWithoutInputStillRenderAsOneTurn() {
        let entries: [TraceEntry] = [
            .tool("read", summary: "a.md", status: .ok),
            .output("好了")
        ]
        let turns = AgentTurn.turns(from: entries)
        XCTAssertEqual(turns.count, 1)
        XCTAssertNil(turns[0].input)
        XCTAssertEqual(turns[0].id, entries[0].id)
        XCTAssertEqual(turns[0].steps.count, 1)
        XCTAssertEqual(turns[0].outputs.count, 1)
    }

    func testRunningStepMarksTurnLive() {
        var turns = AgentTurn.turns(from: [.input("搜一下"), .tool("web_search", summary: "字体", status: .running)])
        XCTAssertTrue(turns[0].isRunning)
        turns = AgentTurn.turns(from: [.input("搜一下"), .tool("web_search", summary: "字体", status: .ok), .output("结论")])
        XCTAssertFalse(turns[0].isRunning)
    }

    func testFailedOutputStaysInOutputs() {
        let turns = AgentTurn.turns(from: [.input("改"), .tool("canvas.update_text", status: .ok), .output("Key 不对", failed: true)])
        XCTAssertEqual(turns[0].outputs.count, 1)
        XCTAssertEqual(turns[0].outputs[0].status, .failed)
        XCTAssertFalse(turns[0].isRunning)
    }

    func testEmptyEntriesProduceNoTurns() {
        XCTAssertTrue(AgentTurn.turns(from: []).isEmpty)
    }

    func testTurnFromRunCarriesOutcomeAndChangeSet() {
        let cs = UUID()
        let run = TraceRun(id: UUID(), startedAt: Date(timeIntervalSince1970: 10), seconds: 4.2,
                           entries: [.input("加一块"), .tool("canvas.add_block", status: .ok), .output("加好了")],
                           changeSetID: cs, outcome: .overBudget, question: nil, model: "deepseek-flash")
        let turn = AgentTurn.from(run: run)
        XCTAssertEqual(turn.id, run.id)
        XCTAssertEqual(turn.input?.summary, "加一块")
        XCTAssertEqual(turn.steps.count, 1)
        XCTAssertEqual(turn.outputs.map(\.summary), ["加好了"])
        XCTAssertEqual(turn.outcome, .overBudget)
        XCTAssertEqual(turn.changeSetID, cs)
        XCTAssertEqual(turn.durationSeconds, 4.2)
    }
}
