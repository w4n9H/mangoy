import Foundation

/// 确定性排版器（P2 §4.4）：**模型只给顺序与语义，坐标全在这里算**。
///
/// 为什么必须确定性：同一份 draft 跑两次要 byte-identical，否则"同一产物两次排版不一样"
/// 就说明坐标里掺了随机/时间/环境。这里没有 Date、没有随机、没有视图测量以外的输入。
///
/// 两趟：
/// 1. 只有文本 → 按字数估行数，高 = `44 + 17.4 × 行数`（还不知道字宽，只能估）；
/// 2. 块视图量出真实高度后，用实测值重算 y（行高 = 本行最高块 + 行距 36），**一次 setFrames**。
///
/// 变的是高度，不变的是列：列宽只按画布宽度选（340 → 300 → 260），**从不缩字号**。
/// 块多（15–20+）时按每列约 4 块加列，画布装不下再由 `fittedCanvas` 撑大（上限 `CanvasDefaults.maxSize`）。
public enum CanvasLayoutPacker {

    public static let columnWidths: [CGFloat] = [340, 300, 260]
    public static let columnGap: CGFloat = 40
    public static let rowGap: CGFloat = 36
    public static let margin: CGFloat = 80
    /// 估算用的行高与上下内边距（P1 实测：块内 13pt 正文行高约 17.4）
    public static let lineHeight: CGFloat = 17.4
    public static let verticalPadding: CGFloat = 44
    /// 块内左右内边距之和（估宽用）
    static let textInset: CGFloat = 28
    /// 中文一字 13pt（`fontScale: medium` 下正文约 13）
    static let charWidth: CGFloat = 13
    public static let maxColumns = 6

    public struct Result: Hashable, Sendable {
        /// 与输入 sections **同序**（排版顺序在 `order` 里）
        public var frames: [Frame]
        /// 排版顺序（原下标）：lead → 其它 → claim → citation
        public var order: [Int]
        public var columns: Int
        public var columnWidth: CGFloat
        /// 高度是估的还是实测的
        public var estimated: Bool
        /// 内容超出画布（只夹进界内，不缩字号 —— UI 该提示"块太多"）
        public var overflowed: Bool
        /// 未夹进界内前的内容占位（两倍边距 + 总列宽 / 内容底边 + 下边距）
        public var contentSize: Size
    }

    /// 每列约 4 块（1–4 → 1 列、5–8 → 2 列…），最多 6 列 —— 15–20 块也能摊得开。
    public static func columnCount(for count: Int) -> Int {
        guard count > 4 else { return 1 }
        return min(maxColumns, Int((Double(count) / 4).rounded(.up)))
    }

    /// §4.4 的顺序：`lead` 永远第一块；`claim` / `citation` 靠后（结论与出处垫底比夹在中间好读）。
    public static func layoutOrder(_ sections: [CanvasDraft.Section]) -> [Int] {
        let lead = sections.firstIndex { $0.role == .lead }
        var rest = Array(sections.indices)
        if let lead { rest.removeAll { $0 == lead } }
        let middle = rest.filter { sections[$0].role != .claim && sections[$0].role != .citation }
        let claims = rest.filter { sections[$0].role == .claim }
        let citations = rest.filter { sections[$0].role == .citation }
        return (lead.map { [$0] } ?? []) + middle + claims + citations
    }

    public static func estimatedHeight(text: String, width: CGFloat) -> CGFloat {
        let perLine = max(1, (width - textInset) / charWidth)
        var lines = 0
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            lines += max(1, Int((displayWidth(line) / perLine).rounded(.up)))
        }
        let height = verticalPadding + lineHeight * CGFloat(max(lines, 1))
        return max(Frame.minHeight, (height).rounded())
    }

    /// 一个字符占几个中文宽（ASCII 约半个）
    static func displayWidth<S: StringProtocol>(_ text: S) -> CGFloat {
        var width: CGFloat = 0
        for character in text {
            let wide = character.unicodeScalars.contains { $0.value >= 0x2E80 }
            width += wide ? 1 : 0.55
        }
        return width
    }

    /// 画布装不下内容时就地撑大（宽高各自取 max，封顶 `CanvasDefaults.maxSize`）。
    public static func fittedCanvas(sections: [CanvasDraft.Section], desired: Size) -> Size {
        guard !sections.isEmpty else { return desired }
        let probe = pack(sections: sections, canvas: desired)
        guard probe.overflowed else { return desired }
        let width = min(max(desired.width, probe.contentSize.width.rounded(.up)), CanvasDefaults.maxSize.width)
        let height = min(max(desired.height, probe.contentSize.height.rounded(.up)), CanvasDefaults.maxSize.height)
        return Size(width: width, height: height)
    }

    /// - Parameters:
    ///   - measuredHeights: 第二趟传实测高度（与 `sections` 同序）；`nil` = 第一趟估算
    public static func pack(sections: [CanvasDraft.Section],
                            canvas: Size,
                            measuredHeights: [CGFloat]? = nil) -> Result {
        guard !sections.isEmpty else {
            return Result(frames: [], order: [], columns: 1,
                          columnWidth: columnWidths[0], estimated: true, overflowed: false,
                          contentSize: Size(width: margin * 2, height: margin * 2))
        }

        let columns = columnCount(for: sections.count)
        // 列宽按画布宽度挑最小够用的那一档：**先缩列宽，绝不缩字号**
        let fits: (CGFloat) -> Bool = { width in
            margin * 2 + CGFloat(columns) * width + CGFloat(columns - 1) * columnGap <= canvas.width
        }
        let width = columnWidths.first(where: fits) ?? columnWidths[columnWidths.count - 1]

        func height(_ index: Int, _ width: CGFloat) -> CGFloat {
            if let measuredHeights, measuredHeights.indices.contains(index) {
                return max(Frame.minHeight, measuredHeights[index].rounded())
            }
            return estimatedHeight(text: sections[index].text, width: width)
        }

        let order = layoutOrder(sections)
        let spanWidth = CGFloat(columns) * width + CGFloat(columns - 1) * columnGap
        var frames = Array(repeating: Frame(x: margin, y: margin, width: width, height: Frame.minHeight),
                           count: sections.count)
        var rest = order
        var top = margin

        // lead 跨列：口径与配色（`DraftComposer.style(isLead:)`）一致 —— 只看**排版序第一块**，
        // 不看模型给的 role。模型漏给 `lead` 时按 role 判会让右列顶上留一整块空洞（P2.5 真机）。
        // 1 列时 spanWidth 就等于列宽，退化成"第一块"。
        if let first = rest.first {
            let h = height(first, spanWidth)
            frames[first] = Frame(x: margin, y: margin, width: spanWidth, height: h)
            top = margin + h + rowGap
            rest.removeFirst()
        }

        // 其余按顺序填列，每列块数差 ≤ 1（均衡优先于"detail 紧跟 point 同列"，后者靠顺序自然成立）
        let perColumn = distribute(rest.count, into: columns)
        var columnTop = Array(repeating: top, count: columns)
        var cursor = 0
        for column in 0..<columns {
            for _ in 0..<perColumn[column] where cursor < rest.count {
                let index = rest[cursor]
                cursor += 1
                let h = height(index, width)
                frames[index] = Frame(x: margin + CGFloat(column) * (width + columnGap),
                                      y: columnTop[column],
                                      width: width,
                                      height: h)
                columnTop[column] += h + rowGap
            }
        }

        let bottom = frames.map(\.maxY).max() ?? 0
        let contentSize = Size(width: margin * 2 + spanWidth, height: bottom + margin)
        let overflowed = bottom + margin > canvas.height || margin * 2 + spanWidth > canvas.width
        if overflowed {
            // 只夹进界内（块不能被拖出画布，命令层也会拒）；重叠是超载的必然结果，UI 要提示
            frames = frames.map { $0.clamped(to: canvas) }
        }
        return Result(frames: frames, order: order, columns: columns,
                      columnWidth: width, estimated: measuredHeights == nil, overflowed: overflowed,
                      contentSize: contentSize)
    }

    /// 把 `count` 个块均衡分到 `columns` 列（前 rem 列各多一个）
    static func distribute(_ count: Int, into columns: Int) -> [Int] {
        guard columns > 0 else { return [] }
        let base = count / columns
        let rem = count % columns
        return (0..<columns).map { $0 < rem ? base + 1 : base }
    }
}
