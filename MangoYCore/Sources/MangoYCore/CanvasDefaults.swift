import CoreGraphics

/// P0/D4 定死的画布上限。放在 Core 里而不是视图里：门禁要能在没有 GUI 的情况下验它，
/// 且 P2 之后 Agent 侧校验用的是同一份数字。
public enum CanvasDefaults {
    public static let size = CGSize(width: 2400, height: 1600)
    public static let minSize = CGSize(width: 1024, height: 768)
    public static let maxSize = CGSize(width: 4096, height: 3072)

    public static let blockLimit = 200
    public static let blockWarnAt = 180
    public static let minBlockSize = CGSize(width: 120, height: 44)
    public static let maxBlockText = 16_000
    public static let undoDepth = 50

    public static var canvasRect: CGRect {
        CGRect(origin: .zero, size: size)
    }

    /// 画布尺寸夹到 [minSize, maxSize]；只夹边，不改比例。
    public static func clampSize(_ size: CGSize) -> CGSize {
        CGSize(
            width: min(max(size.width, minSize.width), maxSize.width),
            height: min(max(size.height, minSize.height), maxSize.height)
        )
    }
}
