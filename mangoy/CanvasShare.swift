import AppKit
import SwiftUI
import UniformTypeIdentifiers
import MangoYCore

/// 画布分享 / 导出（对齐 MangoX `MessageImageShare`）：
/// 把整张画布渲染成 2x PNG —— 「分享」写进剪贴板（PNG + TIFF 双格式，带底部署名行），
/// 「导出」走 `NSSavePanel` 存成干净的 PNG 文件。
///
/// 为什么不用 `ImageRenderer`：沿用 MangoX 踩过的结论 —— `NSHostingView` + 离屏 borderless
/// 窗口 + `cacheDisplay` 才是动态色与 SwiftUI 文本最稳的离屏通道（`ImageRenderer` 在
/// 滚动容器 / 动态色上出过空白）。
/// 分享按钮五态（与 MangoX 分享按钮同款）
enum CanvasShareState: Equatable {
    case idle, rendering, copied, failed
}

@MainActor
enum CanvasShare {

    // MARK: - 视图 → PNG

    /// 出图。`includeFooter` = true 带底部署名行（分享用）；false 为干净画布（存文件用）。
    static func makePNG(_ model: WorkspaceModel, includeFooter: Bool, scale: CGFloat = 2) -> Data? {
        guard let canvas = model.canvas else { return nil }
        let blocks = model.blocks
        let relations = model.relations()
        let dark = NSApp.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        let stamp = DateFormatter()
        stamp.locale = Locale(identifier: "en_US_POSIX")
        stamp.dateFormat = "yyyy/MM/dd HH:mm"

        let crop = layoutRect(canvas: canvas, blocks: blocks)
        let width = crop.width
        let height = crop.height + (includeFooter ? CanvasShareView.footerHeight : 0)
        let root = CanvasShareView(
            canvas: canvas,
            blocks: blocks,
            relations: relations,
            viewport: crop,
            caption: includeFooter ? canvas.title : nil,
            dateText: stamp.string(from: Date())
        )
        .environment(\.colorScheme, dark ? .dark : .light)

        let host = NSHostingView(rootView: root)
        host.frame = NSRect(x: 0, y: 0, width: width, height: height)
        let win = NSWindow(contentRect: host.frame, styleMask: [.borderless],
                           backing: .buffered, defer: false)
        win.appearance = NSApp.effectiveAppearance
        win.contentView = host
        // 离屏排版四拍：SwiftUI 首帧后才把文字 / 关系排完（与 MangoX 同节奏）
        for _ in 0..<4 {
            RunLoop.current.run(until: Date().addingTimeInterval(0.03))
            host.layoutSubtreeIfNeeded()
            host.displayIfNeeded()
        }

        let pxW = Int((width * scale).rounded())
        let pxH = Int((height * scale).rounded())
        guard pxW > 0, pxH > 0,
              let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pxW, pixelsHigh: pxH,
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                         isPlanar: false, colorSpaceName: .deviceRGB,
                                         bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        rep.size = NSSize(width: width, height: height)
        host.cacheDisplay(in: host.bounds, to: rep)
        withExtendedLifetime(win) {}   // 窗口要活到出图这一行
        return rep.representation(using: .png, properties: [:])
    }

    /// 导出 / 分享的取景框：有块时裁到内容外扩 56pt（留出关系标签与呼吸感），
    /// 空画布退化为整张画布 —— 否则 2400×1600 的成品八成是空白。
    private static func layoutRect(canvas: CanvasModel, blocks: [Block], pad: CGFloat = 56) -> CGRect {
        let full = CGRect(x: 0, y: 0, width: canvas.size.width, height: canvas.size.height)
        guard let first = blocks.first else { return full }
        var minX = first.frame.x, minY = first.frame.y
        var maxX = first.frame.x + first.frame.width
        var maxY = first.frame.y + first.frame.height
        for block in blocks.dropFirst() {
            minX = min(minX, block.frame.x)
            minY = min(minY, block.frame.y)
            maxX = max(maxX, block.frame.x + block.frame.width)
            maxY = max(maxY, block.frame.y + block.frame.height)
        }
        let x = max(full.minX, minX - pad)
        let y = max(full.minY, minY - pad)
        let r = min(full.maxX, maxX + pad)
        let b = min(full.maxY, maxY + pad)
        return CGRect(x: x, y: y, width: max(r - x, 1), height: max(b - y, 1))
    }

    // MARK: - 分享（复制到剪贴板）

    /// PNG + TIFF 都写：一部分老 IM 只认 TIFF（同 MangoX `MessageImageShare.writeBothFormats`）。
    static func copyImage(_ model: WorkspaceModel) -> Bool {
        guard let png = makePNG(model, includeFooter: true) else { return false }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.declareTypes([.png, .tiff], owner: nil)
        let pngOK = pb.setData(png, forType: .png)
        let tiffOK = NSImage(data: png)?.tiffRepresentation.map { pb.setData($0, forType: .tiff) } ?? false
        return pngOK || tiffOK
    }

    // MARK: - 导出（存文件）

    @discardableResult
    static func writePNG(_ model: WorkspaceModel, to url: URL, includeFooter: Bool = false) -> Bool {
        guard let png = makePNG(model, includeFooter: includeFooter) else { return false }
        do {
            try png.write(to: url, options: .atomic)
            return true
        } catch {
            return false
        }
    }

    /// 弹出保存面板：选路径 → 写干净画布 PNG。成功后 `flash` 一行提示。
    static func exportPNG(_ model: WorkspaceModel) {
        guard let canvas = model.canvas else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.canCreateDirectories = true
        panel.title = "导出画布图片"
        panel.nameFieldStringValue = suggestedName(canvas.title)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        if writePNG(model, to: url, includeFooter: false) {
            model.flash("已导出画布图片：\(url.lastPathComponent)")
        } else {
            model.errorMessage = "导出画布图片失败"
        }
    }

    static func suggestedName(_ title: String) -> String {
        let cleaned = title
            .components(separatedBy: CharacterSet(charactersIn: "/\\:*?\"<>|\n\r"))
            .joined(separator: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return (cleaned.isEmpty ? "画布" : cleaned) + ".png"
    }
}

extension WorkspaceModel {
    /// 分享画布图片（复制进剪贴板，⇧⌘E）
    @discardableResult
    func shareCanvasImage() -> Bool {
        let ok = CanvasShare.copyImage(self)
        if ok {
            flash("已复制画布图片")
        } else {
            errorMessage = "分享画布图片失败"
        }
        return ok
    }

    /// 导出画布图片为 PNG 文件…
    func exportCanvasImage() { CanvasShare.exportPNG(self) }
}

// MARK: - 导出画布视图（纯静态，不含选中框 / 手柄 / 菜单）

private struct CanvasShareView: View {
    static let footerHeight: CGFloat = 44

    let canvas: CanvasModel
    let blocks: [Block]
    let relations: [Relation]
    let viewport: CGRect
    let caption: String?
    let dateText: String

    private var childCounts: [BlockID: Int] {
        var counts: [BlockID: Int] = [:]
        for block in blocks {
            if let g = block.groupID { counts[g, default: 0] += 1 }
        }
        return counts
    }

    var body: some View {
        let counts = childCounts
        VStack(alignment: .leading, spacing: 0) {
            ZStack(alignment: .topLeading) {
                MangoTheme.canvasPaper
                CanvasShareRelationLayer(canvasSize: canvas.size, blocks: blocks, relations: relations)
                    .offset(x: -viewport.minX, y: -viewport.minY)
                ForEach(blocks) { block in
                    CanvasShareBlockView(block: block, groupChildCount: counts[block.id] ?? 0)
                        .offset(x: block.frame.x - viewport.minX, y: block.frame.y - viewport.minY)
                }
            }
            .frame(width: viewport.width, height: viewport.height, alignment: .topLeading)
            .clipped()

            if let caption {
                HStack(spacing: 6) {
                    Text(verbatim: "MangoY")
                        .font(MangoType.ui)
                        .fontWeight(.semibold)
                        .foregroundStyle(MangoTheme.textSecondary)
                    Text(verbatim: "·")
                        .font(MangoType.meta)
                        .foregroundStyle(MangoTheme.textMuted)
                    Text(verbatim: caption)
                        .font(MangoType.meta)
                        .foregroundStyle(MangoTheme.textSecondary)
                        .lineLimit(1)
                    Text(verbatim: "·")
                        .font(MangoType.meta)
                        .foregroundStyle(MangoTheme.textMuted)
                    Text(verbatim: dateText)
                        .font(MangoType.meta)
                        .foregroundStyle(MangoTheme.textMuted)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 20)
                .frame(width: viewport.width, height: Self.footerHeight, alignment: .leading)
                .background(MangoTheme.bgBase)
                .overlay(alignment: .top) {
                    Rectangle().fill(MangoTheme.divider).frame(height: 1)
                }
            }
        }
        .frame(width: viewport.width, alignment: .leading)
        .background(MangoTheme.canvasPaper)
    }
}

private struct CanvasShareBlockView: View {
    let block: Block
    let groupChildCount: Int
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        if block.kind == .group {
            groupBlock
        } else {
            contentBlock
        }
    }

    private var groupBlock: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 4) {
                Image(systemName: "square.on.square.dashed").font(MangoType.micro)
                Text("分组 · \(groupChildCount) 块").font(MangoType.meta)
            }
            .foregroundStyle(MangoTheme.textSecondary)
            Spacer(minLength: 0)
        }
        .padding(8)
        .frame(width: block.frame.width, height: block.frame.height, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous)
            .fill(MangoTheme.textMuted.opacity(0.06)))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
            .strokeBorder(MangoTheme.textMuted.opacity(0.30),
                          style: StrokeStyle(lineWidth: MangoTheme.Metric.hairline, dash: [4, 3])))
    }

    private var contentBlock: some View {
        let palette = BlockAppearance.tint(block.style, dark: colorScheme == .dark)
        return VStack(alignment: .leading, spacing: 4) {
            if hasHeader { header }
            if !block.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                MarkdownBlocksView(blocks: MarkdownParser.parse(block.text), style: block.style, zoom: 1)
            }
        }
        .padding(10)
        .frame(width: block.frame.width, height: block.frame.height, alignment: .topLeading)
        .clipped()
        .foregroundStyle(palette.foreground)
        .background(BlockBackground(style: block.style))
    }

    private var hasHeader: Bool {
        block.kind != .text || !(block.title ?? "").isEmpty
    }

    private var header: some View {
        HStack(spacing: 4) {
            Image(systemName: iconName)
                .font(MangoType.micro)
                .foregroundStyle(MangoTheme.textSecondary)
            if let title = block.title, !title.isEmpty {
                Text(title)
                    .font(MangoType.ui)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
    }

    private var iconName: String {
        switch block.kind {
        case .text: return "text.alignleft"
        case .webSummary: return "globe"
        case .docSummary: return "doc.text"
        case .group: return "square.on.square.dashed"
        }
    }
}

/// 静态关系层：线 + 箭头 + 标签胶囊（无按钮/手势；几何与 `RelationLayer` 同口径）。
private struct CanvasShareRelationLayer: View {
    let canvasSize: Size
    let blocks: [Block]
    let relations: [Relation]
    private let blockIndex: [BlockID: Block]

    init(canvasSize: Size, blocks: [Block], relations: [Relation]) {
        self.canvasSize = canvasSize
        self.blocks = blocks
        self.relations = relations
        var index: [BlockID: Block] = [:]
        index.reserveCapacity(blocks.count)
        for block in blocks { index[block.id] = block }
        self.blockIndex = index
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            Canvas { context, _ in
                for relation in relations {
                    guard let from = blockIndex[relation.from],
                          let to = blockIndex[relation.to] else { continue }
                    let start = borderPoint(of: from, toward: center(of: to))
                    let end = borderPoint(of: to, toward: center(of: from))
                    let color = MangoTheme.textMuted.opacity(0.55)
                    var line = Path()
                    line.move(to: start)
                    line.addLine(to: end)
                    context.stroke(line, with: .color(color), lineWidth: 1.2)
                    let angle = atan2(end.y - start.y, end.x - start.x)
                    arrow(in: &context, tip: end, pointingAt: angle, color: color)
                    if relation.bidirectional {
                        arrow(in: &context, tip: start, pointingAt: angle + .pi, color: color)
                    }
                }
            }
            .allowsHitTesting(false)

            ForEach(relations) { relation in
                if let pill = pillPoint(for: relation) {
                    labelPill(relation).position(pill)
                }
            }
        }
        .frame(width: canvasSize.width, height: canvasSize.height, alignment: .topLeading)
    }

    private func labelPill(_ relation: Relation) -> some View {
        HStack(spacing: 3) {
            if relation.bidirectional {
                Image(systemName: "arrow.left.arrow.right").font(MangoType.micro)
            }
            Text(RelationLabelText.short(relation.label)).font(MangoType.micro)
        }
        .foregroundStyle(MangoTheme.textSecondary)
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .background(Capsule().fill(MangoTheme.surface))
        .overlay(Capsule().strokeBorder(MangoTheme.border, lineWidth: MangoTheme.Metric.hairline))
    }

    // MARK: - 几何（与 RelationLayer 同口径）

    private func center(of block: Block) -> CGPoint {
        CGPoint(x: block.frame.x + block.frame.width / 2,
                y: block.frame.y + block.frame.height / 2)
    }

    private func borderPoint(of block: Block, toward target: CGPoint, gap: CGFloat = 2) -> CGPoint {
        let c = center(of: block)
        let dx = target.x - c.x
        let dy = target.y - c.y
        guard dx != 0 || dy != 0 else { return c }
        let halfW = block.frame.width / 2 + gap
        let halfH = block.frame.height / 2 + gap
        let tx = dx == 0 ? CGFloat.greatestFiniteMagnitude : halfW / abs(dx)
        let ty = dy == 0 ? CGFloat.greatestFiniteMagnitude : halfH / abs(dy)
        let t = min(tx, ty)
        return CGPoint(x: c.x + dx * t, y: c.y + dy * t)
    }

    private func pillPoint(for relation: Relation) -> CGPoint? {
        guard let from = blockIndex[relation.from],
              let to = blockIndex[relation.to] else { return nil }
        let a = borderPoint(of: from, toward: center(of: to))
        let b = borderPoint(of: to, toward: center(of: from))
        let mid = CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)
        let length = hypot(b.x - a.x, b.y - a.y)
        guard length < 34 else { return mid }
        guard length > 0 else { return CGPoint(x: mid.x + 21, y: mid.y) }
        let nx = -(b.y - a.y) / length
        let ny = (b.x - a.x) / length
        return CGPoint(x: mid.x + nx * 21, y: mid.y + ny * 21)
    }

    private func arrow(in context: inout GraphicsContext, tip: CGPoint,
                       pointingAt angle: CGFloat, color: Color) {
        let length: CGFloat = 7
        let spread: CGFloat = 0.45
        var head = Path()
        head.move(to: tip)
        head.addLine(to: CGPoint(x: tip.x - cos(angle - spread) * length,
                                 y: tip.y - sin(angle - spread) * length))
        head.addLine(to: CGPoint(x: tip.x - cos(angle + spread) * length,
                                 y: tip.y - sin(angle + spread) * length))
        head.closeSubpath()
        context.fill(head, with: .color(color))
    }
}
