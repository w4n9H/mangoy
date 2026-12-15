import SwiftUI
import MangoYCore

/// 关系层：线画在块**下面**，语义标签做成可点的小胶囊。
/// 实线 = 用户显式建立；虚线留给 P4 的"共享标签"弱关联（这里不出现）。
///
/// P6.2：不再自己观察 model——由 `CanvasBoardContent` 显式传入快照（blocks / relations /
/// zoom / selectedRelation / linkDrag）。平移等无关状态变化时整层不重算。
struct RelationLayer: View {
    let model: WorkspaceModel
    let blocks: [Block]
    let relations: [Relation]
    let zoom: CGFloat
    let selectedRelation: RelationID?
    let linkDrag: LinkDrag?
    /// 端点查找表：200 块 × 每条关系线性 first(where:) 是 O(n·m)，一次 body 建一次字典
    private let blockIndex: [BlockID: Block]

    init(
        model: WorkspaceModel,
        blocks: [Block],
        relations: [Relation],
        zoom: CGFloat,
        selectedRelation: RelationID?,
        linkDrag: LinkDrag?
    ) {
        self.model = model
        self.blocks = blocks
        self.relations = relations
        self.zoom = zoom
        self.selectedRelation = selectedRelation
        self.linkDrag = linkDrag
        var index: [BlockID: Block] = [:]
        index.reserveCapacity(blocks.count)
        for block in blocks { index[block.id] = block }
        self.blockIndex = index
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            SwiftUI.Canvas { context, _ in
                for relation in relations {
                    guard let from = blockIndex[relation.from],
                          let to = blockIndex[relation.to]
                    else { continue }
                    // 端点裁到块边框外侧：线不进块内，箭头才不会被块盖住
                    let start = borderPoint(of: from, toward: center(of: to))
                    let end = borderPoint(of: to, toward: center(of: from))
                    let selected = selectedRelation == relation.id
                    let color = selected ? MangoTheme.accent : MangoTheme.textMuted.opacity(0.55)
                    let width: CGFloat = selected ? 1.8 : 1.2

                    var line = Path()
                    line.move(to: start)
                    line.addLine(to: end)
                    context.stroke(line, with: .color(color), lineWidth: width)

                    let angle = atan2(end.y - start.y, end.x - start.x)
                    arrow(in: &context, tip: end, pointingAt: angle, color: color)
                    if relation.bidirectional {
                        arrow(in: &context, tip: start, pointingAt: angle + .pi, color: color)
                    }
                }

                // 正在拉的线：虚线预览，松手前不发命令
                if let drag = linkDrag, let point = drag.point,
                   let source = blockIndex[drag.from] {
                    let target = CGPoint(x: point.x * zoom, y: point.y * zoom)
                    var preview = Path()
                    preview.move(to: borderPoint(of: source, toward: target))
                    preview.addLine(to: target)
                    context.stroke(
                        preview,
                        with: .color(MangoTheme.accent),
                        style: StrokeStyle(lineWidth: 1.5, dash: [4, 3])
                    )
                }
            }
            // Canvas 会吃掉落在画布空白处的一切点击——不给它关掉命中测试，
            // 框选/双击加块/平移三个手势全都收不到事件（P1.6 走查才发现）。
            // 标签胶囊是独立子视图，仍然可点。
            .allowsHitTesting(false)

            ForEach(relations) { relation in
                if let pill = pillPoint(for: relation) {
                    labelPill(relation)
                        .position(pill)
                }
            }
        }
    }
    // MARK: - 几何

    private func center(of block: Block) -> CGPoint {
        CGPoint(
            x: (block.frame.x + block.frame.width / 2) * zoom,
            y: (block.frame.y + block.frame.height / 2) * zoom
        )
    }

    private func pillPoint(for relation: Relation) -> CGPoint? {
        guard let from = blockIndex[relation.from],
              let to = blockIndex[relation.to]
        else { return nil }
        let a = borderPoint(of: from, toward: center(of: to))
        let b = borderPoint(of: to, toward: center(of: from))
        let mid = CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)

        // 两块挨得紧时，居中的胶囊会把两头箭头全吃掉——标签让位，贴到线的一侧。
        let length = hypot(b.x - a.x, b.y - a.y)
        guard length < Self.pillRoom else { return mid }
        guard length > 0 else { return CGPoint(x: mid.x + Self.pillRoom / 2 + 4, y: mid.y) }
        let nx = -(b.y - a.y) / length
        let ny = (b.x - a.x) / length
        let offset = Self.pillRoom / 2 + 4
        return CGPoint(x: mid.x + nx * offset, y: mid.y + ny * offset)
    }

    /// 胶囊高度 ~20 + 两端各留一个箭头的位置
    private static let pillRoom: CGFloat = 34

    /// 中心朝 target 的射线与块边框的交点（外扩 gap），保证线与箭头都落在块外。
    private func borderPoint(of block: Block, toward target: CGPoint, gap: CGFloat = 2) -> CGPoint {
        let c = center(of: block)
        let dx = target.x - c.x
        let dy = target.y - c.y
        guard dx != 0 || dy != 0 else { return c }
        let halfW = block.frame.width * zoom / 2 + gap
        let halfH = block.frame.height * zoom / 2 + gap
        let tx = dx == 0 ? CGFloat.greatestFiniteMagnitude : halfW / abs(dx)
        let ty = dy == 0 ? CGFloat.greatestFiniteMagnitude : halfH / abs(dy)
        let t = min(tx, ty)
        return CGPoint(x: c.x + dx * t, y: c.y + dy * t)
    }

    /// tip 落在块边框外，所以不必再往内缩——缩了就钻回块里被遮住。
    private func arrow(in context: inout GraphicsContext, tip: CGPoint, pointingAt angle: CGFloat, color: Color) {
        let length: CGFloat = 7
        let spread: CGFloat = 0.45
        var head = Path()
        head.move(to: tip)
        head.addLine(to: CGPoint(
            x: tip.x - cos(angle - spread) * length,
            y: tip.y - sin(angle - spread) * length
        ))
        head.addLine(to: CGPoint(
            x: tip.x - cos(angle + spread) * length,
            y: tip.y - sin(angle + spread) * length
        ))
        head.closeSubpath()
        context.fill(head, with: .color(color))
    }

    // MARK: - 标签胶囊

    private func labelPill(_ relation: Relation) -> some View {
        let selected = selectedRelation == relation.id
        return Button {
            model.selectedRelation = selected ? nil : relation.id
        } label: {
            HStack(spacing: 3) {
                if relation.bidirectional {
                    Image(systemName: "arrow.left.arrow.right").font(MangoType.micro)
                }
                Text(RelationLabelText.short(relation.label))
                    .font(MangoType.micro)
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(
                Capsule().fill(MangoTheme.surface)
            )
            .overlay(
                Capsule().strokeBorder(selected ? MangoTheme.accent : MangoTheme.border,
                                       lineWidth: selected ? 1.5 : MangoTheme.Metric.hairline)
            )
            .foregroundStyle(selected ? MangoTheme.accentAction : MangoTheme.textSecondary)
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button("删除关系", role: .destructive) {
                model.selectedRelation = relation.id
                model.deleteSelectedRelation()
            }
        }
        .help("\(RelationLabelText.full(relation.label)) · 点选后可按 Delete 删除")
    }
}

enum RelationLabelText {
    static func short(_ label: RelationLabel) -> String {
        switch label {
        case .supports: return "支持"
        case .cites: return "引用"
        case .contrasts: return "对比"
        case .extends: return "延伸"
        }
    }

    static func full(_ label: RelationLabel) -> String {
        switch label {
        case .supports: return "支持：B 是 A 的论据"
        case .cites: return "引用：B 引用了 A"
        case .contrasts: return "对比：A 与 B 观点相反"
        case .extends: return "延伸：B 是 A 的延伸"
        }
    }
}
