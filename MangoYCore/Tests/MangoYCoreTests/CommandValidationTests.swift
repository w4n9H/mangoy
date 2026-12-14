import XCTest
@testable import MangoYCore

/// 命令层校验：边界、上限、截断。**校验在 Core 里做，不靠 UI 拦**——P2 的 Agent 走同一入口。
@MainActor
final class CommandValidationTests: XCTestCase {
    func testCanvasTitleMustNotBeBlank() throws {
        let store = TestRig.store()
        XCTAssertThrowsError(try store.apply(.createCanvas(title: "   ", size: TestRig.canvasSize))) { error in
            XCTAssertEqual(error as? CommandError, .emptyCanvasTitle)
        }
        XCTAssertTrue(store.canvases().isEmpty)
    }

    func testBlockOutsideCanvasIsRejected() throws {
        let store = TestRig.store()
        let canvas = try TestRig.canvas(store)

        // 右边界外 1pt
        XCTAssertThrowsError(
            try store.apply(
                .addBlock(
                    canvas: canvas,
                    kind: .text,
                    frame: Frame(x: 2300, y: 100, width: 320, height: 180),
                    title: nil,
                    text: "",
                    source: nil
                ),
                now: TestRig.t0
            )
        ) { error in
            guard case .frameOutsideCanvas? = error as? CommandError else {
                return XCTFail("期望 frameOutsideCanvas，实际 \(error)")
            }
        }

        // 刚好贴边可以
        let ok = try store.apply(
            .addBlock(
                canvas: canvas,
                kind: .text,
                frame: Frame(x: 2400 - 320, y: 1600 - 180, width: 320, height: 180),
                title: nil,
                text: "",
                source: nil
            ),
            now: TestRig.t0
        )
        XCTAssertNotNil(ok.newID)
        XCTAssertEqual(store.blocks(in: canvas).count, 1)
    }

    func testBlockSmallerThanMinimumIsRejected() throws {
        let store = TestRig.store()
        let canvas = try TestRig.canvas(store)
        XCTAssertThrowsError(
            try store.apply(
                .addBlock(
                    canvas: canvas,
                    kind: .text,
                    frame: Frame(x: 0, y: 0, width: 60, height: 30),
                    title: nil,
                    text: "",
                    source: nil
                ),
                now: TestRig.t0
            )
        ) { error in
            guard case .frameTooSmall? = error as? CommandError else {
                return XCTFail("期望 frameTooSmall，实际 \(error)")
            }
        }
    }

    func testBlockLimitIsHardStopAt200() throws {
        let store = TestRig.store()
        let canvas = try TestRig.canvas(store)
        for index in 0..<CanvasDefaults.blockLimit {
            let column = index % 4
            let row = index / 4
            try TestRig.block(
                store,
                canvas: canvas,
                frame: Frame(x: CGFloat(column) * 130, y: CGFloat(row % 30) * 50, width: 120, height: 44)
            )
        }
        XCTAssertEqual(store.blocks(in: canvas).count, CanvasDefaults.blockLimit)

        XCTAssertThrowsError(
            try store.apply(
                .addBlock(
                    canvas: canvas,
                    kind: .text,
                    frame: Frame(x: 0, y: 1500, width: 120, height: 44),
                    title: nil,
                    text: "",
                    source: nil
                ),
                now: TestRig.t0
            )
        ) { error in
            XCTAssertEqual(error as? CommandError, .blockLimitReached(limit: CanvasDefaults.blockLimit))
        }
        XCTAssertEqual(store.blocks(in: canvas).count, CanvasDefaults.blockLimit)
    }

    func testLongTextIsTruncatedWithNotice() throws {
        let store = TestRig.store()
        let canvas = try TestRig.canvas(store)
        let long = String(repeating: "字", count: CanvasDefaults.maxBlockText + 50)
        let result = try store.apply(
            .addBlock(
                canvas: canvas,
                kind: .docSummary,
                frame: Frame(x: 0, y: 0, width: 400, height: 200),
                title: "标题",
                text: long,
                source: nil
            ),
            now: TestRig.t0
        )
        XCTAssertEqual(result.notices.count, 1)
        guard case .textTruncated(_, let kept) = result.notices[0] else {
            return XCTFail("期望 textTruncated")
        }
        XCTAssertEqual(kept, CanvasDefaults.maxBlockText)

        let blockID = BlockID(raw: try XCTUnwrap(result.newID))
        XCTAssertEqual(store.block(blockID)?.text.count, CanvasDefaults.maxBlockText)
    }

    func testOversizedCanvasIsClampedWithNotice() throws {
        let store = TestRig.store()
        let tooBig = Size(width: 9999, height: 9999)
        let result = try store.apply(.createCanvas(title: "大", size: tooBig), now: TestRig.t0)
        XCTAssertEqual(result.notices.count, 1)
        let canvasID = CanvasID(raw: try XCTUnwrap(result.newID))
        // 夹到允许的最大尺寸（4096×3072），不是夹回默认值
        XCTAssertEqual(store.canvas(canvasID)?.size, Size(CanvasDefaults.maxSize))
    }
}
