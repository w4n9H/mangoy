import XCTest
@testable import MangoYCore

// P6.3 §5.3：本地指标五项信号、7 天 / ISO 周边界、撤销扣减、坏行跳过、清空、
// 序列化不含敏感字段。全部用构造夹具 + 页面级时间断言，不依赖系统当前时间。

final class MetricsTests: XCTestCase {
    /// 2026-12-16 12:00 UTC（周三，ISO 周起点 = 2026-12-14 00:00 UTC）
    private let base = Date(timeIntervalSince1970: 1_797_422_400)
    private let hour: TimeInterval = 3600
    private let day: TimeInterval = 86400

    private func ago(_ seconds: TimeInterval) -> Date {
        base.addingTimeInterval(seconds)
    }

    private func event(_ kind: MetricEvent.Kind, at offset: TimeInterval,
                       canvas: String? = nil, session: UUID? = nil,
                       tab: String? = nil, source: String? = nil) -> MetricEvent {
        MetricEvent(at: ago(offset), kind: kind, canvasID: canvas,
                    sessionID: session, tab: tab, source: source)
    }

    // MARK: - 序列化与敏感字段

    func testEncodedEventHasOnlyAllowedKeys() throws {
        let sample = MetricEvent(at: base, kind: .searchSubmitted, canvasID: "c1",
                                 sessionID: UUID(), tab: "search", source: "library")
        let data = try JSONEncoder().encode(sample)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let allowed: Set<String> = ["id", "at", "kind", "canvasID", "sessionID", "tab", "source"]
        XCTAssertEqual(Set(object.keys), allowed)
        let text = String(decoding: data, as: UTF8.self)
        for forbidden in ["query", "token", "key", "text", "url", "question"] {
            XCTAssertFalse(text.lowercased().contains("\"\(forbidden)\""), "不应序列化 \(forbidden)")
        }
    }

    // MARK: - 五项公式

    func testInputToCanvasRatio() {
        let events: [MetricEvent] = [
            event(.inputSubmitted, at: -hour),
            event(.inputSubmitted, at: -hour + 100),
            event(.inputSubmitted, at: -hour + 200),
            event(.inputSubmitted, at: -hour + 300),
            event(.inputSubmitted, at: -hour + 400),
            event(.canvasGenerated, at: -1000, canvas: "c1"),
            event(.canvasGenerated, at: -500, canvas: "c2"),
            // 超过 7 天窗口的不算
            event(.inputSubmitted, at: -8 * day),
            event(.canvasGenerated, at: -8 * day, canvas: "old"),
        ]
        let summary = MetricsCalculator.summary(events: events, now: base)
        XCTAssertEqual(summary.inputToCanvas.numerator, 2)
        XCTAssertEqual(summary.inputToCanvas.denominator, 5)
        XCTAssertEqual(summary.inputToCanvas.value ?? -1, 0.4, accuracy: 0.0001)
    }

    func testContinuedEditingWithinSevenDays() {
        let events: [MetricEvent] = [
            event(.canvasGenerated, at: -3 * day, canvas: "c1"),
            event(.canvasGenerated, at: -3 * day, canvas: "c2"),
            event(.canvasGenerated, at: -3 * day, canvas: "c3"),
        ]
        let edits: [MetricHumanEdit] = [
            // c1：生成后 2 天编辑 → 计入
            MetricHumanEdit(canvasID: "c1", at: ago(-1 * day)),
            // c2：生成后约 8 天才编辑 → 不计入
            MetricHumanEdit(canvasID: "c2", at: ago(5 * day - hour)),
            // c3：生成之前的编辑不算
            MetricHumanEdit(canvasID: "c3", at: ago(-4 * day)),
        ]
        let summary = MetricsCalculator.summary(events: events, now: base, humanEdits: edits)
        XCTAssertEqual(summary.continuedEditing.numerator, 1)
        XCTAssertEqual(summary.continuedEditing.denominator, 3)
    }

    func testMultiTurnCompletionWithUndoDeduction() {
        let events: [MetricEvent] = []
        let turns: [MetricAgentTurn] = [
            // canvas A：三轮连续修改，第二轮 done 但 1h 内被撤销，第三轮失败
            MetricAgentTurn(canvasID: "A", at: ago(-3 * day), done: true),
            MetricAgentTurn(canvasID: "A", at: ago(-2 * day), done: true),
            MetricAgentTurn(canvasID: "A", at: ago(-1 * day), done: false),
            // canvas B：只有一轮 → 不算多轮任务
            MetricAgentTurn(canvasID: "B", at: ago(-2 * day), done: true),
            // canvas C：两轮，第二轮 done 且撤销发生在 24h 之后 → 仍算完成
            MetricAgentTurn(canvasID: "C", at: ago(-3 * day), done: true),
            MetricAgentTurn(canvasID: "C", at: ago(-2 * day), done: true),
        ]
        let undos: [MetricUndo] = [
            MetricUndo(canvasID: "A", at: ago(-2 * day + hour)),
            MetricUndo(canvasID: "C", at: ago(-2 * day + 25 * hour)),
        ]
        let summary = MetricsCalculator.summary(events: events, now: base,
                                                agentTurns: turns, undos: undos)
        // 多轮任务 = A 的第 2/3 轮 + C 的第 2 轮 = 3；完成 = C 的第 2 轮 = 1
        XCTAssertEqual(summary.multiTurnCompletion.denominator, 3)
        XCTAssertEqual(summary.multiTurnCompletion.numerator, 1)
    }

    func testSearchToResultRatio() {
        let a = UUID()
        let b = UUID()
        let events: [MetricEvent] = [
            event(.searchSubmitted, at: -5000, session: a, tab: "search"),
            event(.searchSubmitted, at: -4000, session: b, tab: "ask"),
            event(.resultOpened, at: -4500, session: a, tab: "search", source: "search"),
            // b 会话的跳转发生在 7 天窗口外 → 不计入
            event(.resultOpened, at: -8 * day, session: b, tab: "ask", source: "ask"),
        ]
        let summary = MetricsCalculator.summary(events: events, now: base)
        XCTAssertEqual(summary.searchToResult.numerator, 1)
        XCTAssertEqual(summary.searchToResult.denominator, 2)
    }

    func testWeeklyReopenedUsesISOWeeksAndOlderCanvasesOnly() {
        // 夹具锚点 base = 2026-12-16 12:00 UTC（周三），ISO 周起点 = 2026-12-14（周一）00:00 UTC
        let weekStart = ago(-2 * day - 12 * hour)
        let created: [String: Date] = [
            "old": ago(-6 * day),                      // 上周创建 → 本周打开计入
            "exact": weekStart,                        // 恰好本周一创建 → 不计入
            "new": weekStart.addingTimeInterval(hour), // 本周创建 → 不计入
            "sunday": ago(-2 * day - 13 * hour),       // 上周日创建 → 不计入
        ]
        let events: [MetricEvent] = [
            event(.canvasOpened, at: 0, canvas: "old"),
            event(.canvasOpened, at: 0, canvas: "old"),            // 重复打开只算一次
            event(.canvasOpened, at: 0, canvas: "exact"),
            event(.canvasOpened, at: 0, canvas: "new"),
            event(.canvasOpened, at: -2 * day - 13 * hour, canvas: "sunday"),
        ]
        let summary = MetricsCalculator.summary(events: events, now: base,
                                                canvasCreatedAt: created)
        XCTAssertEqual(summary.weeklyReopened, 1)

        // ISO 周起点边界：周一 00:00 打开计入，周日前 1 秒不计入
        let boundaryEvents: [MetricEvent] = [
            MetricEvent(at: weekStart, kind: .canvasOpened, canvasID: "old"),
            MetricEvent(at: weekStart.addingTimeInterval(-1), kind: .canvasOpened, canvasID: "otherOld"),
        ]
        let oldCreated = weekStart.addingTimeInterval(-10)
        let boundary = MetricsCalculator.summary(
            events: boundaryEvents, now: base,
            canvasCreatedAt: ["old": oldCreated, "otherOld": oldCreated]
        )
        XCTAssertEqual(boundary.weeklyReopened, 1)
    }

    func testNoSamplesYieldNilRatio() {
        let summary = MetricsCalculator.summary(events: [], now: base)
        XCTAssertNil(summary.inputToCanvas.value)
        XCTAssertNil(summary.continuedEditing.value)
        XCTAssertNil(summary.multiTurnCompletion.value)
        XCTAssertNil(summary.searchToResult.value)
        XCTAssertEqual(summary.weeklyReopened, 0)
    }

    // MARK: - 存储：坏行 / 清空 / 裁剪

    func testStoreSkipsBadLinesAndClears() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("metrics-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("metrics/events.jsonl")
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let valid = try encoder.encode(event(.inputSubmitted, at: -10))
        var raw = Data()
        raw.append(valid); raw.append(0x0A)
        raw.append(Data("{not json".utf8)); raw.append(0x0A)
        raw.append(Data("{\"id\":\"x\"}".utf8)); raw.append(0x0A)
        raw.append(valid); raw.append(0x0A)
        try raw.write(to: url)

        let store = MetricsStore(url: url)
        let all = await store.all()
        XCTAssertEqual(all.count, 2)
        let skipped = await store.lastSkippedLineCount
        XCTAssertEqual(skipped, 2)

        await store.record(event(.searchSubmitted, at: 0, session: UUID(), tab: "search"))
        let after = await store.all()
        XCTAssertEqual(after.count, 3)

        await store.clear()
        let cleared = await store.all()
        XCTAssertTrue(cleared.isEmpty)
    }

    func testStoreTrimsWhenOverOneMegabyte() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("metrics-trim-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("metrics/events.jsonl")
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)

        let filler = String(repeating: "a", count: 500)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        var raw = Data()
        for index in 0..<2200 {
            let item = MetricEvent(at: ago(TimeInterval(index)), kind: .canvasOpened,
                                   canvasID: "c\(index)", source: filler)
            raw.append(try encoder.encode(item))
            raw.append(0x0A)
        }
        XCTAssertGreaterThan(raw.count, MetricsStore.maxFileBytes)
        try raw.write(to: url)

        let store = MetricsStore(url: url)
        await store.record(MetricEvent(at: ago(9999), kind: .inputSubmitted))
        let remaining = await store.all()
        // 写入新事件后文件超过 1MB：裁剪保留最近 2000 条（含刚写入的那条）
        XCTAssertEqual(remaining.count, MetricsStore.trimKeepCount)
        XCTAssertEqual(remaining.first?.canvasID, "c201")
        XCTAssertEqual(remaining.last?.kind, .inputSubmitted)
    }
}
