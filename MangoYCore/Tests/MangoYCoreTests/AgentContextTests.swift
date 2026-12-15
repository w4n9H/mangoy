import XCTest
@testable import MangoYCore

/// P3 §4.1 跨轮前情：只带最近 3 个未撤销轮、单行截断、总长 ≤600、ask 承接、冲突提示。
final class AgentContextTests: XCTestCase {
    private func turn(_ input: String, _ result: String, outcome: TurnOutcome = .done, question: String? = nil) -> PriorTurn {
        PriorTurn(input: input, result: result, outcome: outcome, question: question)
    }

    func testKeepsOnlyLastThreeTurns() {
        let turns = (1...5).map { turn("第\($0)句", "结果\($0)") }
        let block = AgentContext.priorBlock(turns: turns)
        XCTAssertTrue(block.contains("第3句"))
        XCTAssertTrue(block.contains("第4句"))
        XCTAssertTrue(block.contains("第5句"))
        XCTAssertFalse(block.contains("第1句"))
        XCTAssertFalse(block.contains("第2句"))
        XCTAssertTrue(block.hasPrefix("【前情】"))
        XCTAssertEqual(block.split(separator: "\n").count, 4, "标题 + 3 行")
        XCTAssertTrue(block.contains("- 你：第3句 → 结果3"))
    }

    func testConflictHintIsFixedText() {
        let block = AgentContext.priorBlock(turns: [turn("改短", "改了 b2")])
        XCTAssertTrue(block.contains("冲突时以【当前画布】为准"), "前情只是索引，当前摘要才是权威")
    }

    func testLongInputAndResultAreClippedToSingleLine() {
        let long = String(repeating: "长", count: 200) + "\n带换行"
        let block = AgentContext.priorBlock(turns: [turn(long, long)])
        let bodyLine = block.split(separator: "\n").dropFirst().first.map(String.init) ?? ""
        XCTAssertFalse(bodyLine.contains("\n"))
        XCTAssertTrue(bodyLine.contains("…"))
        // 80 字截断 + 省略号；整行里"长"字不会出现 200 次
        XCTAssertLessThan(bodyLine.count, 200)
    }

    func testTotalBudgetNeverExceeds600() {
        let long = String(repeating: "字", count: 120)
        var turns = (1...3).map { turn("\($0)\(long)", "\($0)\(long)", outcome: .done) }
        turns[turns.count - 1] = turn("最后一句", "改好了", outcome: .asked, question: String(repeating: "问", count: 200))
        let block = AgentContext.priorBlock(turns: turns)
        XCTAssertLessThanOrEqual(block.count, AgentContext.totalLimit)
        XCTAssertTrue(block.hasPrefix("【前情】"))
        XCTAssertTrue(block.contains("最后一句"), "最近一轮永远保留")
        XCTAssertTrue(block.contains("上一轮你问了："))
    }

    func testAskedTurnCarriesQuestionIntoNextPrompt() {
        let block = AgentContext.priorBlock(turns: [
            turn("把上面那块改短", "先问了一句（等你回答）", outcome: .asked, question: "指哪一块？（候选 b2、b3）"),
            turn("b2", "改短了 b2"),
        ])
        // 最后一条不是 asked：不挂"上一轮你问了"
        XCTAssertFalse(block.contains("上一轮你问了"))

        let askedLast = AgentContext.priorBlock(turns: [
            turn("把上面那块改短", "先问了一句（等你回答）", outcome: .asked, question: "指哪一块？（候选 b2、b3）"),
        ])
        XCTAssertTrue(askedLast.contains("上一轮你问了：指哪一块？（候选 b2、b3）"))
    }

    func testEmptyTurnsYieldEmptyBlock() {
        XCTAssertEqual(AgentContext.priorBlock(turns: []), "")
    }

    func testUndoneTurnsAreExcludedFromPrior() {
        let cs1 = UUID()
        let cs2 = UUID()
        let runs: [TraceRun] = [
            TraceRun(entries: [.input("第一句"), .output("改好了")], changeSetID: cs1, outcome: .done),
            TraceRun(entries: [.input("第二句"), .output("也改好了")], changeSetID: cs2, outcome: .done),
        ]
        let kept = AgentContext.priorTurns(from: runs) { $0 == cs2 }
        XCTAssertEqual(kept.map(\.input), ["第一句"], "撤销的那一轮不能当现状喂回去")

        let all = AgentContext.priorTurns(from: runs)
        XCTAssertEqual(all.map(\.input), ["第一句", "第二句"])
        XCTAssertEqual(all[0].result, "改好了")
    }

    func testPriorTurnsDescribeNonDoneOutcomes() {
        let runs: [TraceRun] = [
            TraceRun(entries: [.input("搜"), .output("到 60 秒上限了：已完成 2 个动作。")], outcome: .overBudget),
            TraceRun(entries: [.input("停"), .output("已停止")], outcome: .cancelled),
            TraceRun(entries: [.input("炸"), .output("网络断了", failed: true)], outcome: .failed),
            TraceRun(entries: [.input("崩"), .output("上次异常退出，这一轮没跑完", failed: true)], outcome: .interrupted),
        ]
        let turns = AgentContext.priorTurns(from: runs)
        XCTAssertEqual(turns.count, 4)
        XCTAssertEqual(turns[0].result, "到 60 秒上限了：已完成 2 个动作。")
        XCTAssertEqual(turns[1].result, "已取消（本轮改动已撤回）")
        XCTAssertEqual(turns[2].result, "网络断了")
        XCTAssertEqual(turns[3].result, "上次异常退出（本轮改动已撤回）")
    }
}
