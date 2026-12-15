import SwiftUI
import MangoYCore

/// P4 §5：图谱面。节点 = 画布，实线 = 显式关联，虚线 = 共享标签（派生）。
/// Core 的 `CanvasGraph` 算快照与确定性布局，这里只负责画、缩放平移、选中与建边删边。
struct GraphPane: View {
    @EnvironmentObject private var model: WorkspaceModel

    /// 拖节点时的临时位移（屏幕坐标，松手才落进 pinned）
    @State private var dragPreview: DragPreview?
    /// 正在给哪张画布建关联（弹出可选画布 + 语义标签的面板）
    @State private var linkSource: CanvasID?
    @State private var panBase: CGSize?
    @State private var zoomBase: CGFloat?
    @State private var hoveredNode: CanvasID?

    private static let nodeSize = CGSize(width: 128, height: 44)

    var body: some View {
        VStack(spacing: 0) {
            filterBar
            MangoDivider()
            #if DEBUG
            graphArea
                .overlay(alignment: .topLeading) {
                    PerfFrameProbe()
                        .frame(width: 1, height: 1)
                        .allowsHitTesting(false)
                }
            #else
            graphArea
            #endif
        }
        .background(MangoTheme.canvasPaper)
        .onDeleteCommand { model.deleteGraphSelection() }
        .sheet(
            isPresented: Binding(
                get: { linkSource != nil },
                set: { if !$0 { linkSource = nil } }
            )
        ) {
            if let source = linkSource {
                CanvasLinkSheet(source: source, onCancel: { linkSource = nil }, onConfirm: { target, label, bidirectional in
                    model.linkCanvases(from: source, to: target, label: label, bidirectional: bidirectional)
                    linkSource = nil
                })
            }
        }
    }

    // MARK: - 顶部过滤条

    private var filterBar: some View {
        HStack(spacing: 10) {
            HStack(spacing: 5) {
                Image(systemName: "magnifyingglass")
                    .font(MangoType.ui)
                    .foregroundStyle(MangoTheme.textTertiary)
                TextField("按标题过滤画布", text: Binding(
                    get: { model.graphQuery },
                    set: { model.setGraphQuery($0) }
                ))
                .textFieldStyle(.plain)
                .font(MangoType.body)
                .foregroundStyle(MangoTheme.textPrimary)
                if !model.graphQuery.isEmpty {
                    Button {
                        model.setGraphQuery("")
                    } label: {
                        Image(systemName: "xmark.circle.fill").font(MangoType.meta)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(MangoTheme.textMuted)
                }
            }
            .padding(.horizontal, 8)
            .frame(height: 30)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(MangoTheme.inputWell))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(MangoTheme.border, lineWidth: MangoTheme.Metric.hairline))
            .frame(width: 200)

            let options = model.tagOptions()
            if !options.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 5) {
                        ForEach(options, id: \.tag.id) { option in
                            tagChip(option.tag, count: option.count)
                        }
                    }
                }
            }

            Spacer(minLength: 0)

            Text("\(model.graphSnapshot.nodes.count) 张画布 · \(explicitEdgeCount) 条关联")
                .font(MangoType.meta)
                .foregroundStyle(MangoTheme.textTertiary)
                .monospacedDigit()
                .lineLimit(1)

            Button("重新排布") {
                model.resetGraphLayout()
            }
            .buttonStyle(.plain)
            .font(MangoType.meta)
            .foregroundStyle(MangoTheme.textSecondary)
            .help("清空拖拽位置，按确定性力导向重新排布")

            Button {
                fitGraph()
            } label: {
                Image(systemName: "arrow.up.left.and.arrow.down.right")
                    .font(MangoType.ui)
            }
            .buttonStyle(.plain)
            .foregroundStyle(MangoTheme.textSecondary)
            .help("适应内容")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }

    private var explicitEdgeCount: Int {
        model.graphSnapshot.edges.filter(\.isExplicit).count
    }

    private func tagChip(_ tag: Tag, count: Int) -> some View {
        let selected = model.graphTag == tag.id
        return Button {
            model.toggleGraphTag(tag.id)
        } label: {
            Text("\(tag.name) \(count)")
                .font(MangoType.meta)
                .monospacedDigit()
                .padding(.horizontal, 8)
                .frame(height: 22)
                .background(
                    Capsule().fill(selected ? MangoTheme.accentSoft : MangoTheme.inputWell)
                )
                .overlay(
                    Capsule().strokeBorder(selected ? MangoTheme.accent : Color.clear,
                                           lineWidth: MangoTheme.Metric.hairline)
                )
                .foregroundStyle(selected ? MangoTheme.accentAction : MangoTheme.textSecondary)
        }
        .buttonStyle(.plain)
        .help(selected ? "点击取消标签过滤" : "只看带这个标签的画布")
    }

    // MARK: - 图谱画布（缩放/平移/节点）

    private var graphArea: some View {
        GeometryReader { proxy in
            let size = proxy.size
            let positions = effectivePositions(size: size)
            let snapshot = model.graphSnapshot
            let selectedNode = model.graphSelected
            let neighbors = selectedNode.map { neighborSet(of: $0, in: snapshot) } ?? []

            ZStack(alignment: .topLeading) {
                Color.clear
                    .contentShape(Rectangle())
                    .gesture(backgroundPanGesture)
                    .simultaneousGesture(magnifyGesture)
                    .simultaneousGesture(TapGesture().onEnded {
                        model.selectGraphNode(nil)
                        model.selectGraphEdge(nil)
                    })

                edgeLines(size: size, positions: positions, snapshot: snapshot, selectedNode: selectedNode, selectedEdge: model.graphSelectedEdge)
                    .allowsHitTesting(false)

                // 边的命中区：点线选中，显式关联可右键删除
                ForEach(snapshot.edges) { edge in
                    if let a = positions[edge.from], let b = positions[edge.to], a != b {
                        GraphEdgeHitShape(from: a, to: b, width: 14)
                            .fill(Color.primary.opacity(0.001))
                            .contentShape(GraphEdgeHitShape(from: a, to: b, width: 14))
                            .onTapGesture { model.selectGraphEdge(edge) }
                            .contextMenu {
                                if case .explicit(let link) = edge.kind {
                                    Button("删除关联", role: .destructive) {
                                        model.unlinkCanvases(link.id)
                                    }
                                } else {
                                    Text("共享标签是派生的，不能直接删除")
                                }
                            }
                    }
                }

                // 边标签胶囊：实线常显；虚线只在选中/悬停相关节点时显示
                ForEach(snapshot.edges) { edge in
                    let active = model.graphSelectedEdge?.id == edge.id
                        || (selectedNode != nil && (edge.from == selectedNode || edge.to == selectedNode))
                    if edge.isExplicit || active {
                        edgePill(edge, positions: positions, active: active)
                    }
                }

                ForEach(snapshot.nodes) { node in
                    if let point = positions[node.canvas] {
                        nodeView(
                            node,
                            selected: selectedNode == node.canvas,
                            dimmed: !(selectedNode == nil || selectedNode == node.canvas || neighbors.contains(node.canvas))
                        )
                        .position(point)
                        .simultaneousGesture(nodeDragGesture(node))
                        .gesture(
                            TapGesture(count: 2).onEnded {
                                model.openFromGraph(node.canvas)
                            }
                            .exclusively(before: TapGesture(count: 1).onEnded {
                                model.selectGraphNode(node.canvas)
                            })
                        )
                    }
                }

                emptyState(snapshot: snapshot)

                if let selected = selectedNode, let node = snapshot.node(selected) {
                    summaryCard(node)
                        .frame(width: 250)
                        .padding(.trailing, 16)
                        .padding(.top, 14)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                        .transition(.opacity)
                }
            }
            .clipped()
            .onAppear {
                model.graphViewport = size
                if model.graphNeedsInitialFit { fitGraph(size: size) }
            }
            .onChange(of: size) { _, newSize in
                model.graphViewport = newSize
                if model.graphNeedsInitialFit { fitGraph(size: newSize) }
            }
            .onChange(of: model.graphNeedsInitialFit) { _, needs in
                if needs { fitGraph(size: size) }
            }
            .onChange(of: model.graphSnapshot) { _, _ in
                if model.graphNeedsInitialFit { fitGraph(size: size) }
            }
        }
    }

    private func neighborSet(of canvas: CanvasID, in snapshot: GraphSnapshot) -> Set<CanvasID> {
        var result: Set<CanvasID> = []
        for edge in snapshot.edges {
            if edge.from == canvas { result.insert(edge.to) }
            if edge.to == canvas { result.insert(edge.from) }
        }
        return result
    }

    // MARK: - 坐标换算

    /// 画布逻辑坐标 → 视口屏幕坐标（含缩放/平移和正在拖的临时位移）
    private func effectivePositions(size: CGSize) -> [CanvasID: CGPoint] {
        let zoom = max(model.graphZoom, 0.001)
        let cx = size.width / 2 + model.graphPan.width
        let cy = size.height / 2 + model.graphPan.height
        var result: [CanvasID: CGPoint] = [:]
        for (id, base) in model.graphPositions {
            var point = base
            if let preview = dragPreview, preview.canvas == id {
                point.x += preview.translation.width / zoom
                point.y += preview.translation.height / zoom
            }
            result[id] = CGPoint(x: point.x * zoom + cx, y: point.y * zoom + cy)
        }
        return result
    }

    private func fitGraph(size: CGSize? = nil) {
        let viewport = size ?? model.graphViewport
        defer { model.graphNeedsInitialFit = false }
        guard viewport.width > 0, viewport.height > 0 else { return }
        let points = model.graphSnapshot.nodes.compactMap { model.graphPositions[$0.canvas] }
        guard !points.isEmpty else { return }

        let rect = points.reduce(CGRect.null) { rect, point in
            rect.union(CGRect(
                x: point.x - Self.nodeSize.width / 2,
                y: point.y - Self.nodeSize.height / 2,
                width: Self.nodeSize.width,
                height: Self.nodeSize.height
            ))
        }
        let padding: CGFloat = 56
        let target = rect.insetBy(dx: -padding, dy: -padding)
        let scale = min(viewport.width / target.width, viewport.height / target.height)
        model.graphZoom = max(0.25, min(1.4, scale))
        model.graphPan = CGSize(
            width: -rect.midX * model.graphZoom,
            height: -rect.midY * model.graphZoom
        )
    }

    // MARK: - 手势

    private var backgroundPanGesture: some Gesture {
        DragGesture(minimumDistance: 2)
            .onChanged { value in
                if panBase == nil { panBase = model.graphPan }
                guard let base = panBase else { return }
                model.graphPan = CGSize(
                    width: base.width + value.translation.width,
                    height: base.height + value.translation.height
                )
            }
            .onEnded { _ in panBase = nil }
    }

    private var magnifyGesture: some Gesture {
        MagnifyGesture()
            .onChanged { value in
                if zoomBase == nil { zoomBase = model.graphZoom }
                guard let base = zoomBase else { return }
                model.graphZoom = min(2.5, max(0.2, base * value.magnification))
            }
            .onEnded { _ in zoomBase = nil }
    }

    private func nodeDragGesture(_ node: GraphNode) -> some Gesture {
        DragGesture(minimumDistance: 4)
            .onChanged { value in
                dragPreview = DragPreview(canvas: node.canvas, translation: value.translation)
            }
            .onEnded { value in
                defer { dragPreview = nil }
                guard let base = model.graphPositions[node.canvas] else { return }
                let zoom = max(model.graphZoom, 0.001)
                let next = CGPoint(
                    x: base.x + value.translation.width / zoom,
                    y: base.y + value.translation.height / zoom
                )
                model.pinGraphNode(node.canvas, at: next)
            }
    }

    // MARK: - 节点视图

    private func nodeView(_ node: GraphNode, selected: Bool, dimmed: Bool) -> some View {
        let links = model.graphLinkCount(for: node.canvas)
        let hovered = hoveredNode == node.canvas
        return VStack(spacing: 2) {
            Text(node.title)
                .font(MangoType.ui)
                .foregroundStyle(selected ? MangoTheme.accentAction : MangoTheme.textPrimary)
                .lineLimit(1)
                .truncationMode(.tail)
            Text("\(node.blockCount) 块 · \(links) 关联")
                .font(MangoType.micro)
                .foregroundStyle(MangoTheme.textTertiary)
                .monospacedDigit()
                .lineLimit(1)
        }
        .padding(.horizontal, 10)
        .frame(width: Self.nodeSize.width, height: Self.nodeSize.height)
        .background(
            RoundedRectangle(cornerRadius: MangoTheme.Radius.lg, style: .continuous)
                .fill(hovered && !selected ? MangoTheme.surfaceRaised : MangoTheme.surface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: MangoTheme.Radius.lg, style: .continuous)
                .strokeBorder(
                    selected ? MangoTheme.accent
                        : (hovered ? MangoTheme.accent.opacity(0.40) : MangoTheme.border),
                    lineWidth: selected ? 2 : MangoTheme.Metric.hairline
                )
        )
        .shadow(color: selected ? MangoTheme.accent.opacity(0.28) : MangoTheme.shadowFloat,
                radius: selected ? 6 : 4, y: 2)
        .scaleEffect(model.graphZoom)
        .opacity(dimmed ? 0.40 : 1)
        .contentShape(RoundedRectangle(cornerRadius: MangoTheme.Radius.lg))
        .onHover { hovering in
            hoveredNode = hovering ? node.canvas : nil
        }
        .help("\(node.title) · 单击选中，双击打开，拖动可钉住位置")
    }

    // MARK: - 边绘制

    private func edgeLines(
        size: CGSize,
        positions: [CanvasID: CGPoint],
        snapshot: GraphSnapshot,
        selectedNode: CanvasID?,
        selectedEdge: GraphEdge?
    ) -> some View {
        let zoom = max(model.graphZoom, 0.2)
        let half = CGSize(
            width: Self.nodeSize.width * zoom / 2 + 2,
            height: Self.nodeSize.height * zoom / 2 + 2
        )
        let neighbors = selectedNode.map { neighborSet(of: $0, in: snapshot) } ?? []

        return SwiftUI.Canvas { context, _ in
            // 先画虚线（贴底），再画实线（浮上层）
            for edge in snapshot.edges where !edge.isExplicit {
                guard let a = positions[edge.from], let b = positions[edge.to] else { continue }
                let isSelected = selectedEdge?.id == edge.id
                let touchesSelected = selectedNode != nil && (edge.from == selectedNode || edge.to == selectedNode)
                let dim = selectedNode != nil && !touchesSelected && !isSelected
                let color: Color = isSelected ? MangoTheme.accent
                    : MangoTheme.textMuted.opacity(dim ? 0.25 : 0.50)
                let (start, end) = clippedEndpoints(a, b, half: half)
                var path = Path()
                path.move(to: start)
                path.addLine(to: end)
                context.stroke(
                    path,
                    with: .color(color),
                    style: StrokeStyle(lineWidth: isSelected ? 1.8 : 1.2, dash: [5, 4])
                )
            }

            for edge in snapshot.edges {
                guard case .explicit(let link) = edge.kind,
                      let a = positions[edge.from], let b = positions[edge.to]
                else { continue }
                let isSelected = selectedEdge?.id == edge.id
                let touchesSelected = selectedNode != nil && (edge.from == selectedNode || edge.to == selectedNode)
                let dim = selectedNode != nil && !touchesSelected && !isSelected
                let active = isSelected || touchesSelected
                let color: Color = isSelected ? MangoTheme.accent
                    : MangoTheme.textMuted.opacity(dim ? 0.25 : (active ? 0.85 : 0.55))
                let width: CGFloat = isSelected ? 1.8 : (active ? 1.6 : 1.2)
                let (start, end) = clippedEndpoints(a, b, half: half)

                var path = Path()
                path.move(to: start)
                path.addLine(to: end)
                context.stroke(path, with: .color(color), lineWidth: width)

                let angle = atan2(end.y - start.y, end.x - start.x)
                arrow(in: &context, tip: end, pointingAt: angle, color: color, scale: max(0.8, min(1.4, zoom)))
                if link.bidirectional {
                    arrow(in: &context, tip: start, pointingAt: angle + .pi, color: color, scale: max(0.8, min(1.4, zoom)))
                }
            }
            _ = neighbors
        }
        .frame(width: size.width, height: size.height)
    }

    /// 端点裁到节点外框边缘：线不进卡片内，箭头不被节点盖住
    private func clippedEndpoints(_ a: CGPoint, _ b: CGPoint, half: CGSize) -> (CGPoint, CGPoint) {
        guard a != b else { return (a, b) }
        func border(_ center: CGPoint, toward target: CGPoint) -> CGPoint {
            let dx = target.x - center.x
            let dy = target.y - center.y
            guard dx != 0 || dy != 0 else { return center }
            let tx = dx == 0 ? CGFloat.greatestFiniteMagnitude : half.width / abs(dx)
            let ty = dy == 0 ? CGFloat.greatestFiniteMagnitude : half.height / abs(dy)
            let t = min(tx, ty)
            return CGPoint(x: center.x + dx * t, y: center.y + dy * t)
        }
        return (border(a, toward: b), border(b, toward: a))
    }

    private func arrow(
        in context: inout GraphicsContext,
        tip: CGPoint,
        pointingAt angle: CGFloat,
        color: Color,
        scale: CGFloat
    ) {
        let length: CGFloat = 7 * scale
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

    // MARK: - 边标签胶囊

    @ViewBuilder
    private func edgePill(_ edge: GraphEdge, positions: [CanvasID: CGPoint], active: Bool) -> some View {
        if let a = positions[edge.from], let b = positions[edge.to] {
            let mid = CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)
            let selectedEdge = model.graphSelectedEdge?.id == edge.id
            let selectedNode = model.graphSelected
            let touchesSelected = selectedNode != nil && (edge.from == selectedNode || edge.to == selectedNode)
            let dim = selectedNode != nil && !touchesSelected && !selectedEdge
            let label = pillText(edge)
            edgePillButton(
                edge,
                mid: mid,
                selected: selectedEdge,
                dim: dim,
                text: label.text,
                isBidirectional: label.bidirectional
            )
        }
    }

    private func pillText(_ edge: GraphEdge) -> (text: String, bidirectional: Bool) {
        switch edge.kind {
        case .explicit(let link):
            return (RelationLabelText.short(link.label), link.bidirectional)
        case .shared(let tags):
            let first = tags.first ?? "标签"
            return (tags.count > 1 ? "\(first) +\(tags.count - 1)" : first, false)
        }
    }

    private func edgePillButton(
        _ edge: GraphEdge,
        mid: CGPoint,
        selected: Bool,
        dim: Bool,
        text: String,
        isBidirectional: Bool
    ) -> some View {
        Button {
            model.selectGraphEdge(edge)
        } label: {
            HStack(spacing: 3) {
                if isBidirectional {
                    Image(systemName: "arrow.left.arrow.right").font(MangoType.micro)
                }
                Text(text).font(MangoType.micro)
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Capsule().fill(MangoTheme.surface))
            .overlay(
                Capsule().strokeBorder(
                    selected ? MangoTheme.accent : MangoTheme.border,
                    lineWidth: selected ? 1.5 : MangoTheme.Metric.hairline
                )
            )
            .foregroundStyle(selected ? MangoTheme.accentAction : MangoTheme.textSecondary)
        }
        .buttonStyle(.plain)
        .opacity(dim ? 0.25 : 1)
        .position(mid)
        .contextMenu {
            if case .explicit(let link) = edge.kind {
                Button("删除关联", role: .destructive) {
                    model.unlinkCanvases(link.id)
                }
            }
        }
    }

    // MARK: - 空态 / 少态提示

    @ViewBuilder
    private func emptyState(snapshot: GraphSnapshot) -> some View {
        let activeCanvases = model.store.canvases().count
        if snapshot.nodes.isEmpty {
            VStack(spacing: 8) {
                Image(systemName: "circle.dashed")
                    .font(MangoType.title)
                    .foregroundStyle(MangoTheme.textTertiary)
                if activeCanvases == 0 {
                    Text("还没有画布")
                        .font(MangoType.section)
                        .foregroundStyle(MangoTheme.textPrimary)
                    Text("先新建一张画布，图谱会在这里长出来")
                        .font(MangoType.meta)
                        .foregroundStyle(MangoTheme.textSecondary)
                } else {
                    Text("没有符合条件的画布")
                        .font(MangoType.section)
                        .foregroundStyle(MangoTheme.textPrimary)
                    Button("清除过滤") {
                        model.graphTag = nil
                        model.graphQuery = ""
                        model.refreshGraph(resetFit: true)
                    }
                    .buttonStyle(.plain)
                    .font(MangoType.meta)
                    .foregroundStyle(MangoTheme.accentAction)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if snapshot.nodes.count == 1 {
            bottomHint("再建一张画布，或用标签把它和其他画布连起来")
        } else if snapshot.edges.isEmpty {
            bottomHint("还没有关联：给画布打上相同标签，或选中节点点「关联到…」")
        }
    }

    private func bottomHint(_ text: String) -> some View {
        Text(text)
            .font(MangoType.meta)
            .foregroundStyle(MangoTheme.textSecondary)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(Capsule().fill(MangoTheme.surface))
            .overlay(Capsule().strokeBorder(MangoTheme.border, lineWidth: MangoTheme.Metric.hairline))
            .shadow(color: MangoTheme.shadowFloat,
                    radius: MangoTheme.shadowFloatRadius,
                    y: MangoTheme.shadowFloatY)
            .padding(.bottom, 16)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
            .allowsHitTesting(false)
    }

    // MARK: - 选中节点摘要卡

    private func summaryCard(_ node: GraphNode) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(node.title)
                    .font(MangoType.section)
                    .foregroundStyle(MangoTheme.textPrimary)
                    .lineLimit(2)
                Spacer(minLength: 0)
                Button {
                    model.selectGraphNode(nil)
                } label: {
                    Image(systemName: "xmark")
                        .font(MangoType.micro)
                        .foregroundStyle(MangoTheme.textSecondary)
                }
                .buttonStyle(.plain)
            }
            Text("\(node.blockCount) 个内容块 · \(model.graphLinkCount(for: node.canvas)) 个关联画布")
                .font(MangoType.meta)
                .foregroundStyle(MangoTheme.textSecondary)
                .monospacedDigit()
            if !node.tags.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 4) {
                        ForEach(node.tags, id: \.self) { tag in
                            Text(tag)
                                .font(MangoType.micro)
                                .padding(.horizontal, 6)
                                .frame(height: 20)
                                .background(Capsule().fill(MangoTheme.inputWell))
                                .foregroundStyle(MangoTheme.textSecondary)
                        }
                    }
                }
            }
            Text("最近编辑 \(Self.relative(node.updatedAt))")
                .font(MangoType.meta)
                .foregroundStyle(MangoTheme.textTertiary)
            MangoDivider()
            HStack(spacing: 8) {
                Button("打开这张画布 →") {
                    model.openFromGraph(node.canvas)
                }
                .buttonStyle(.plain)
                .font(MangoType.ui)
                .foregroundStyle(MangoTheme.accentAction)
                Spacer(minLength: 0)
                Button("关联到…") {
                    linkSource = node.canvas
                }
                .buttonStyle(.plain)
                .font(MangoType.ui)
                .foregroundStyle(MangoTheme.textSecondary)
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: MangoTheme.Radius.lg, style: .continuous)
            .fill(MangoTheme.surface))
        .overlay(RoundedRectangle(cornerRadius: MangoTheme.Radius.lg, style: .continuous)
            .strokeBorder(MangoTheme.border, lineWidth: MangoTheme.Metric.hairline))
        .shadow(color: MangoTheme.shadowFloat,
                radius: MangoTheme.shadowFloatRadius,
                y: MangoTheme.shadowFloatY)
    }

    private static func relative(_ date: Date) -> String {
        let seconds = Date().timeIntervalSince(date)
        if seconds < 60 { return "刚刚" }
        if seconds < 3_600 { return "\(Int(seconds / 60)) 分钟前" }
        if seconds < 86_400 { return "\(Int(seconds / 3_600)) 小时前" }
        if seconds < 604_800 { return "\(Int(seconds / 86_400)) 天前" }
        return date.formatted(.dateTime.month().day())
    }
}

private struct DragPreview {
    let canvas: CanvasID
    var translation: CGSize
}

/// 边的点击命中区：把一条线段变成一个加宽的四边形，供 contentShape 命中测试。
private struct GraphEdgeHitShape: Shape {
    let from: CGPoint
    let to: CGPoint
    let width: CGFloat

    func path(in rect: CGRect) -> Path {
        var path = Path()
        let dx = to.x - from.x
        let dy = to.y - from.y
        let length = sqrt(dx * dx + dy * dy)
        guard length > 0.01 else { return path }
        let nx = -dy / length * width / 2
        let ny = dx / length * width / 2
        path.move(to: CGPoint(x: from.x + nx, y: from.y + ny))
        path.addLine(to: CGPoint(x: to.x + nx, y: to.y + ny))
        path.addLine(to: CGPoint(x: to.x - nx, y: to.y - ny))
        path.addLine(to: CGPoint(x: from.x - nx, y: from.y - ny))
        path.closeSubpath()
        return path
    }
}

/// 建关联面板：可搜索的目标画布 + 语义标签 + 双向开关。
private struct CanvasLinkSheet: View {
    @EnvironmentObject private var model: WorkspaceModel
    let source: CanvasID
    let onCancel: () -> Void
    let onConfirm: (CanvasID, RelationLabel, Bool) -> Void

    @State private var query = ""
    @State private var target: CanvasID?
    @State private var label: RelationLabel = .supports
    @State private var bidirectional = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("把「\(sourceTitle)」关联到…")
                .font(MangoType.section)
                .foregroundStyle(MangoTheme.textPrimary)

            HStack(spacing: 5) {
                Image(systemName: "magnifyingglass")
                    .font(MangoType.ui)
                    .foregroundStyle(MangoTheme.textTertiary)
                TextField("搜索画布标题", text: $query)
                    .textFieldStyle(.plain)
                    .font(MangoType.body)
            }
            .padding(.horizontal, 8)
            .frame(height: 30)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(MangoTheme.inputWell))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(MangoTheme.border, lineWidth: MangoTheme.Metric.hairline))

            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(candidates) { canvas in
                        Button {
                            target = canvas.id
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: target == canvas.id ? "checkmark.circle.fill" : "circle")
                                    .font(MangoType.ui)
                                    .foregroundStyle(target == canvas.id ? MangoTheme.accent : MangoTheme.textTertiary)
                                Text(canvas.title)
                                    .font(MangoType.body)
                                    .foregroundStyle(MangoTheme.textPrimary)
                                    .lineLimit(1)
                                Spacer(minLength: 0)
                                Text("\(model.store.blocks(in: canvas.id).count) 块")
                                    .font(MangoType.meta)
                                    .foregroundStyle(MangoTheme.textTertiary)
                                    .monospacedDigit()
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 5)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(
                                RoundedRectangle(cornerRadius: MangoTheme.Radius.md)
                                    .fill(target == canvas.id ? MangoTheme.selected : .clear)
                            )
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                    if candidates.isEmpty {
                        Text("没有可关联的画布（已排除自己与归档画布）")
                            .font(MangoType.meta)
                            .foregroundStyle(MangoTheme.textSecondary)
                            .padding(.top, 16)
                    }
                }
            }
            .frame(maxHeight: 220)

            Picker("语义", selection: $label) {
                ForEach(RelationLabel.allCases, id: \.self) { item in
                    Text(RelationLabelText.short(item)).tag(item)
                }
            }
            .pickerStyle(.segmented)

            Toggle("双向关联", isOn: $bidirectional)
                .toggleStyle(.checkbox)
                .font(MangoType.body)

            HStack {
                Spacer()
                Button("取消") { onCancel() }
                    .keyboardShortcut(.cancelAction)
                Button("建立关联") {
                    guard let target else { return }
                    onConfirm(target, label, bidirectional)
                }
                .keyboardShortcut(.defaultAction)
                .disabled(target == nil)
            }
        }
        .padding(16)
        .frame(width: 360, height: 430)
    }

    private var sourceTitle: String {
        model.store.canvas(source)?.title ?? "画布"
    }

    private var candidates: [CanvasModel] {
        let keyword = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return model.store.canvases()
            .filter { $0.id != source }
            .filter { keyword.isEmpty || $0.title.localizedCaseInsensitiveContains(keyword) }
    }
}
