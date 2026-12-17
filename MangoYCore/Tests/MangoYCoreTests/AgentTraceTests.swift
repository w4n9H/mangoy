import XCTest
@testable import MangoYCore

/// 右栏 Agent 轨迹（P2a UI 改版）：条目形状、耗时文案、工具调用行「名字 + 参数摘要」。
final class AgentTraceTests: XCTestCase {
    func testThinkingEntryCarriesReasoningAsDetail() {
        let entry = TraceEntry.thinking("先看 b2 现在写了什么", seconds: 1.25)
        XCTAssertEqual(entry.kind, .thinking)
        XCTAssertEqual(entry.title, "思考过程")
        XCTAssertEqual(entry.detail, "先看 b2 现在写了什么")
        XCTAssertEqual(entry.durationText, "1.2s")
    }

    func testEmptyThinkingIsNotExpandable() {
        let entry = TraceEntry.thinking("")
        XCTAssertFalse(entry.isExpandable)
    }

    func testDurationSwitchesFromMillisecondsToSeconds() {
        XCTAssertEqual(TraceEntry.tool("read", summary: "a.md", seconds: 0.392).durationText, "392ms")
        XCTAssertEqual(TraceEntry.tool("read", summary: "a.md", seconds: 1.26).durationText, "1.3s")
        XCTAssertNil(TraceEntry.tool("read").durationText)
    }

    func testOutputFailureUsesFailedStatus() {
        XCTAssertEqual(TraceEntry.output("Key 不对", failed: true).status, .failed)
        XCTAssertEqual(TraceEntry.output("好了").status, .ok)
        XCTAssertFalse(TraceEntry.output("好了").isExpandable, "output 永远展开显示，不给折叠")
    }

    func testToolRowNamesAndSummariesForLoopCalls() throws {
        let call = try ToolCallParser.parse(name: "canvas", arguments: #"{"type":"update_text","block":"b2","text":"12345"}"#)
        XCTAssertEqual(TraceFormatter.callName(call), "canvas.update_text")
        XCTAssertEqual(TraceFormatter.callSummary(call), "b2 · 5 字")
    }

    func testRelationSummaryShowsBothEndsAndLabel() throws {
        let call = try ToolCallParser.parse(name: "canvas", arguments: #"{"type":"add_relation","from":"b2","to":"b5","label":"extends"}"#)
        XCTAssertEqual(TraceFormatter.callName(call), "canvas.add_relation")
        XCTAssertEqual(TraceFormatter.callSummary(call), "加 b2→b5 · extends")
    }

    func testSearchAndReadSummaries() throws {
        let search = try ToolCallParser.parse(name: "search", arguments: #"{"query":"Doris compaction 排查"}"#)
        XCTAssertEqual(TraceFormatter.callName(search), "web_search")
        XCTAssertEqual(TraceFormatter.callSummary(search), "Doris compaction 排查")

        let read = try ToolCallParser.parse(name: "read", arguments: #"{"path":"~/a.md","offset":60,"limit":120}"#)
        XCTAssertEqual(TraceFormatter.callSummary(read), "~/a.md · 从第 60 行起")
    }

    func testAddBlockSummaryMentionsAnchorAndKind() throws {
        let call = try ToolCallParser.parse(name: "canvas", arguments: #"{"type":"add_block","after":"b6","kind":"docSummary","title":"预算","text":"1234"}"#)
        XCTAssertEqual(TraceFormatter.callSummary(call), "after b6 · docSummary 「预算」 · 4 字")
    }
}
