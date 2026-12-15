import XCTest
@testable import MangoYCore

/// P2a §7 增量排版：只动被改的那块所在列、变短不上提、越界夹回标 overflowed、新块让位/另起一列/放不下。
final class IncrementalLayoutTests: XCTestCase {
    private func block(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat = 300, _ h: CGFloat = 200) -> CanvasSnapshot.Item {
        CanvasSnapshot.Item(id: BlockID(), text: "x", frame: Frame(x: x, y: y, width: w, height: h))
    }

    private func snapshot(_ items: [CanvasSnapshot.Item], size: Size = Size(width: 1200, height: 1000)) -> CanvasSnapshot {
        CanvasSnapshot(canvasID: CanvasID(), title: "t", size: size, items: items, relations: [])
    }

    func testGrowingAPushesOnlyTheSameColumnBelow() {
        let a = block(0, 100)
        let b = block(0, 340)        // 同列，在 a 下方
        let c = block(400, 100)      // 另一列，位置比 b 高
        let d = block(400, 340)
        let snap = snapshot([a, b, c, d])

        let result = try! XCTUnwrap(IncrementalLayout.settle(block: a.id, newHeight: 300, in: snap))
        XCTAssertEqual(result.height, 300)
        XCTAssertEqual(result.pushed, [b.id], "只推同列下方那一块，跨列不动")
        XCTAssertFalse(result.overflowed)

        let byID = Dictionary(uniqueKeysWithValues: result.updates.map { ($0.id, $0.frame) })
        XCTAssertEqual(byID[a.id]?.height, 300)
        XCTAssertEqual(byID[b.id]?.y, 440, "b 正好下移 delta=100")
        XCTAssertNil(byID[c.id], "另一列不受影响")
        XCTAssertNil(byID[d.id])
    }

    func testShrinkingDoesNotPullUpAnything() {
        let a = block(0, 100)
        let b = block(0, 340)
        let snap = snapshot([a, b])

        let result = try! XCTUnwrap(IncrementalLayout.settle(block: a.id, newHeight: 80, in: snap))
        XCTAssertTrue(result.pushed.isEmpty, "变短不留白不足为奇 —— 别把人手摆的位置提上去")
        XCTAssertEqual(result.updates.map(\.id), [a.id], "只写自己那一块")
        XCTAssertEqual(result.updates.first?.frame.height, 80)
    }

    func testBottomColumnGetsClampedAndMarkedOverflowed() {
        let a = block(0, 100, 300, 800)
        let b = block(0, 920, 300, 80)   // 已经在底边附近，高度 80 恰好贴底
        let snap = snapshot([a, b])

        let result = try! XCTUnwrap(IncrementalLayout.settle(block: a.id, newHeight: 1200, in: snap))
        let moved = try! XCTUnwrap(result.updates.first { $0.id == b.id }?.frame)
        XCTAssertTrue(result.overflowed)
        XCTAssertEqual(moved.maxY, 1000, "被推出去就夹回画布内")
    }

    func testSettlingUnknownBlockReturnsNil() {
        let snap = snapshot([block(0, 0)])
        XCTAssertNil(IncrementalLayout.settle(block: BlockID(), newHeight: 100, in: snap))
    }

    func testNewBlockAfterMiddleShiftsTheRestOfTheColumnDown() {
        let a = block(0, 80, 320, 200)
        let b = block(0, 316, 320, 200)   // gap 36
        let other = block(400, 80)
        let snap = snapshot([a, b, other])

        let placement = try! XCTUnwrap(IncrementalLayout.placeNewBlock(after: a.id, in: snap))
        XCTAssertEqual(placement.frame.x, 0)
        XCTAssertEqual(placement.frame.y, 316)
        XCTAssertEqual(placement.frame.height, IncrementalLayout.defaultHeight)
        let bAfter = try! XCTUnwrap(placement.shifts.first { $0.id == b.id }?.frame)
        XCTAssertGreaterThanOrEqual(bAfter.y, placement.frame.maxY + IncrementalLayout.gap - 0.01, "新块与下方的 b 不重叠")
        XCTAssertNil(placement.shifts.first { $0.id == other.id }, "跨列不动")
    }

    func testNewBlockWithNoAnchorGoesBelowTheLowestBlock() {
        let a = block(0, 80, 320, 200)
        let b = block(400, 400, 320, 200)
        let snap = snapshot([a, b])

        let placement = try! XCTUnwrap(IncrementalLayout.placeNewBlock(after: nil, in: snap))
        XCTAssertEqual(placement.frame.x, 400)
        XCTAssertEqual(placement.frame.y, 600 + IncrementalLayout.gap)
    }

    func testNewBlockOnEmptyCanvasStartsAtMargin() {
        let placement = try! XCTUnwrap(IncrementalLayout.placeNewBlock(after: nil, in: snapshot([])))
        XCTAssertEqual(placement.frame.x, IncrementalLayout.margin)
        XCTAssertEqual(placement.frame.y, IncrementalLayout.margin)
        XCTAssertEqual(placement.frame.width, IncrementalLayout.defaultWidth)
    }

    func testColumnFullFallsBackToNewColumn() {
        let a = block(0, 800, 320, 180)   // 底下已经放不下（800+180+36+120 > 1000）
        let snap = snapshot([a], size: Size(width: 1200, height: 1000))

        let placement = try! XCTUnwrap(IncrementalLayout.placeNewBlock(after: a.id, in: snap))
        XCTAssertEqual(placement.frame.x, 320 + IncrementalLayout.columnGap)
        XCTAssertEqual(placement.frame.y, 80)
    }

    func testNoRoomOnTheRightReturnsNil() {
        let a = block(0, 800, 800, 180)
        let snap = snapshot([a], size: Size(width: 1000, height: 1000))

        XCTAssertNil(IncrementalLayout.placeNewBlock(after: a.id, in: snap),
                     "放不下要如实返回 nil（调用方报 outside_canvas），不能硬塞重叠")
    }
}
