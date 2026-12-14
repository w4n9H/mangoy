import XCTest
@testable import MangoYCore

/// 测试用的最小铺场：画布/块都是走命令建的，不直接塞 state —— 顺便保证命令层被真实调用。
///
/// 注意：常量放在**非隔离**的位置（默认参数在非隔离上下文求值），
/// 函数才标 @MainActor（它们要碰 CanvasStore）。
enum TestRig {
    static let canvasSize = Size(width: 2400, height: 1600)
    static let t0 = Date(timeIntervalSince1970: 1_760_000_000)

    @MainActor
    static func store() -> CanvasStore { CanvasStore() }

    @MainActor
    @discardableResult
    static func canvas(
        _ store: CanvasStore,
        title: String = "测试画布",
        size: Size = canvasSize
    ) throws -> CanvasID {
        let result = try store.apply(.createCanvas(title: title, size: size), now: t0)
        return CanvasID(raw: try XCTUnwrap(result.newID))
    }

    @MainActor
    @discardableResult
    static func block(
        _ store: CanvasStore,
        canvas: CanvasID,
        frame: Frame = Frame(x: 100, y: 100, width: 320, height: 180),
        kind: BlockKind = .text,
        title: String? = nil,
        text: String = "内容"
    ) throws -> BlockID {
        let result = try store.apply(
            .addBlock(canvas: canvas, kind: kind, frame: frame, title: title, text: text, source: nil),
            now: t0
        )
        return BlockID(raw: try XCTUnwrap(result.newID))
    }
}
