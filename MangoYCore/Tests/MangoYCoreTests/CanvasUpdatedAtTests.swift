import XCTest
@testable import MangoYCore

/// 画布列表的「更新时间」只看内容变更；纯版面量高 / 叠放顺序（block.frames / block.z）不算更新。
/// 回归：点一下画布列表 → 视图量高写 setFrames → 画布立刻变成「刚刚」。
final class CanvasUpdatedAtTests: XCTestCase {

    @MainActor
    func testLayoutOnlyEventsKeepUpdatedAt() throws {
        let store = TestRig.store()
        let canvas = try TestRig.canvas(store)
        let block = try TestRig.block(store, canvas: canvas)
        let created = try XCTUnwrap(store.canvas(canvas)?.updatedAt)
        XCTAssertEqual(created, TestRig.t0)

        let t1 = TestRig.t0.addingTimeInterval(60)
        try store.apply(.setFrames([FrameUpdate(id: block, frame: Frame(x: 100, y: 100, width: 320, height: 240))]), now: t1)
        XCTAssertEqual(store.canvas(canvas)?.updatedAt, created, "量高写的 setFrames 不该刷新更新时间")

        let t2 = TestRig.t0.addingTimeInterval(120)
        try store.apply(.setZ([ZUpdate(id: block, z: 1)]), now: t2)
        XCTAssertEqual(store.canvas(canvas)?.updatedAt, created, "只改叠放顺序不该刷新更新时间")
    }

    @MainActor
    func testContentEventsStillBumpUpdatedAt() throws {
        let store = TestRig.store()
        let canvas = try TestRig.canvas(store)
        let block = try TestRig.block(store, canvas: canvas)

        let t1 = TestRig.t0.addingTimeInterval(60)
        try store.apply(.updateBlockText(block, "改过内容"), now: t1)
        XCTAssertEqual(store.canvas(canvas)?.updatedAt, t1, "正文变更仍要刷新更新时间")

        let t2 = TestRig.t0.addingTimeInterval(120)
        try store.apply(.renameCanvas(canvas, "新标题"), now: t2)
        XCTAssertEqual(store.canvas(canvas)?.updatedAt, t2, "重命名仍要刷新更新时间")
    }
}
