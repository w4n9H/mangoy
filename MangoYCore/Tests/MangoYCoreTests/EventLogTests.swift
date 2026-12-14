import XCTest
@testable import MangoYCore

final class EventLogTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("mangoy-log-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func event(seq: Int, text: String = "内容") -> Event {
        let canvas = CanvasID()
        let block = Block(
            canvasID: canvas,
            kind: .text,
            frame: Frame(x: 0, y: 0, width: 320, height: 180),
            title: "T",
            text: text,
            sourceID: nil,
            groupID: nil,
            z: 0
        )
        return Event(seq: seq, ts: TestRig.t0, cs: UUID(), origin: .human, op: .blockAdd(block, nil))
    }

    func testAppendThenReadRoundTrip() throws {
        let log = EventLog(root: root)
        let canvas = CanvasID()
        let events = [event(seq: 1), event(seq: 2, text: "第二块")]

        try log.append(events, canvas: canvas)
        let result = try log.read(canvas)

        XCTAssertEqual(result.events, events)
        XCTAssertEqual(result.skippedLines, 0)
        XCTAssertEqual(result.lastSeq, 2)
    }

    /// 崩溃最可能留下的就是"最后一行只写了一半"：必须跳过坏行、保住前面的。
    func testHalfWrittenTrailingLineIsSkipped() throws {
        let log = EventLog(root: root)
        let canvas = CanvasID()
        try log.append([event(seq: 1)], canvas: canvas)

        let url = log.fileURL(canvas)
        let half = Data("{\"seq\":2,\"ts\":\"2026-12".utf8)
        let handle = try FileHandle(forWritingTo: url)
        try handle.seekToEnd()
        handle.write(half)
        try handle.close()

        let result = try log.read(canvas)
        XCTAssertEqual(result.events.count, 1, "半行必须被跳过，不是整张画布作废")
        XCTAssertEqual(result.skippedLines, 1)
        XCTAssertEqual(result.lastSeq, 1)

        // 接着写新事件不受半行影响（追加到坏行后面，坏行仍然只是被跳过）
        try log.append([event(seq: 2)], canvas: canvas)
        let after = try log.read(canvas)
        XCTAssertEqual(after.events.map(\.seq), [1, 2])
    }

    func testMissingFileReadsAsEmpty() throws {
        let log = EventLog(root: root)
        let result = try log.read(CanvasID())
        XCTAssertTrue(result.events.isEmpty)
        XCTAssertEqual(result.lastSeq, 0)
    }

    func testCanvasIDsScansOnlyValidDirectories() throws {
        let log = EventLog(root: root)
        let a = CanvasID()
        let b = CanvasID()
        try log.append([event(seq: 1)], canvas: a)
        try log.append([event(seq: 1)], canvas: b)

        // 不是 UUID 的目录名（用户手工建的、别的工具的）必须被忽略
        let junk = root.appendingPathComponent("canvases/not-a-canvas", isDirectory: true)
        try FileManager.default.createDirectory(at: junk, withIntermediateDirectories: true)

        let ids = try log.canvasIDs().sorted { $0.raw.uuidString < $1.raw.uuidString }
        XCTAssertEqual(ids, [a, b].sorted { $0.raw.uuidString < $1.raw.uuidString })
    }

    func testQuarantineMovesFileWithoutLosingIt() throws {
        let log = EventLog(root: root)
        let canvas = CanvasID()
        try log.append([event(seq: 1)], canvas: canvas)

        let moved = try log.quarantine(canvas, reason: "corrupt")
        XCTAssertTrue(FileManager.default.fileExists(atPath: moved.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: log.fileURL(canvas).path))
        let kept = try EventLog(root: root).read(canvas)
        XCTAssertTrue(kept.events.isEmpty)
    }
}
