import XCTest
@testable import MangoYCore

/// P1.1 的占位断言：只锁 P0/D4 的数字，证明门禁的两条分支（单测 / 构建）真的会红。
final class CanvasDefaultsTests: XCTestCase {
    func testDefaultCanvasIs2400x1600() {
        XCTAssertEqual(CanvasDefaults.size, CGSize(width: 2400, height: 1600))
    }

    func testBlockLimits() {
        XCTAssertEqual(CanvasDefaults.blockLimit, 200)
        XCTAssertLessThan(CanvasDefaults.blockWarnAt, CanvasDefaults.blockLimit)
    }

    func testClampSizeKeepsInRange() {
        let small = CanvasDefaults.clampSize(CGSize(width: 10, height: 10))
        XCTAssertEqual(small, CanvasDefaults.minSize)

        let huge = CanvasDefaults.clampSize(CGSize(width: 99_999, height: 99_999))
        XCTAssertEqual(huge, CanvasDefaults.maxSize)

        let inside = CGSize(width: 2400, height: 1600)
        XCTAssertEqual(CanvasDefaults.clampSize(inside), inside)
    }
}
