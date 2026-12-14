import CoreGraphics

/// JSONL 里写成 [w, h] —— 比 {"width":..,"height":..} 短一半，且 grep 得动。
public struct Size: Hashable, Sendable {
    public var width: CGFloat
    public var height: CGFloat

    public init(width: CGFloat, height: CGFloat) {
        self.width = width
        self.height = height
    }

    public init(_ cgSize: CGSize) {
        self.init(width: cgSize.width, height: cgSize.height)
    }

    public var cgSize: CGSize { CGSize(width: width, height: height) }
    public static let zero = Size(width: 0, height: 0)
}

extension Size: Codable {
    public init(from decoder: Decoder) throws {
        var c = try decoder.unkeyedContainer()
        width = try c.decode(CGFloat.self)
        height = try c.decode(CGFloat.self)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.unkeyedContainer()
        try c.encode(width)
        try c.encode(height)
    }
}

/// 块在画布坐标系里的矩形。JSONL 里写成 [x, y, w, h]（与 docs/P1 §5.2 的例子一致）。
public struct Frame: Hashable, Sendable {
    public var x: CGFloat
    public var y: CGFloat
    public var width: CGFloat
    public var height: CGFloat

    public init(x: CGFloat, y: CGFloat, width: CGFloat, height: CGFloat) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    public init(_ rect: CGRect) {
        self.init(x: rect.origin.x, y: rect.origin.y, width: rect.width, height: rect.height)
    }

    public var cgRect: CGRect {
        CGRect(x: x, y: y, width: width, height: height)
    }

    public var maxX: CGFloat { x + width }
    public var maxY: CGFloat { y + height }

    public static let minWidth: CGFloat = 120
    public static let minHeight: CGFloat = 44

    /// D4/P1：块有最小尺寸，小于它就没法编辑。
    public var meetsMinimumSize: Bool {
        width >= Frame.minWidth && height >= Frame.minHeight
    }

    /// 必须完整落在 [0,0,size] 内（P1 的边界是硬约束，不是软提示）。
    public func isInside(canvasSize: Size) -> Bool {
        x >= 0 && y >= 0 && maxX <= canvasSize.width && maxY <= canvasSize.height
    }

    /// 拖到界外时夹回界内（UI 拖动时用；命令层的校验不靠它兜底）。
    public func clamped(to canvasSize: Size) -> Frame {
        let w = min(max(width, Frame.minWidth), canvasSize.width)
        let h = min(max(height, Frame.minHeight), canvasSize.height)
        return Frame(
            x: min(max(x, 0), canvasSize.width - w),
            y: min(max(y, 0), canvasSize.height - h),
            width: w,
            height: h
        )
    }
}

extension Frame: Codable {
    public init(from decoder: Decoder) throws {
        var c = try decoder.unkeyedContainer()
        x = try c.decode(CGFloat.self)
        y = try c.decode(CGFloat.self)
        width = try c.decode(CGFloat.self)
        height = try c.decode(CGFloat.self)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.unkeyedContainer()
        try c.encode(x)
        try c.encode(y)
        try c.encode(width)
        try c.encode(height)
    }
}

/// block.frames 的一次批量更新（一条事件带多个块，撤销时整组回）。
public struct FrameUpdate: Hashable, Sendable {
    public var id: BlockID
    public var frame: Frame

    public init(id: BlockID, frame: Frame) {
        self.id = id
        self.frame = frame
    }
}

extension FrameUpdate: Codable {
    public init(from decoder: Decoder) throws {
        var c = try decoder.unkeyedContainer()
        id = try c.decode(BlockID.self)
        frame = try c.decode(Frame.self)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.unkeyedContainer()
        try c.encode(id)
        try c.encode(frame)
    }
}

/// block.z 的批量更新（前移/后移要换两块的 z，必须是**一条事件**——否则一次操作要撤两次）。
public struct ZUpdate: Hashable, Sendable {
    public var id: BlockID
    public var z: Int

    public init(id: BlockID, z: Int) {
        self.id = id
        self.z = z
    }
}

extension ZUpdate: Codable {
    public init(from decoder: Decoder) throws {
        var c = try decoder.unkeyedContainer()
        id = try c.decode(BlockID.self)
        z = try c.decode(Int.self)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.unkeyedContainer()
        try c.encode(id)
        try c.encode(z)
    }
}
