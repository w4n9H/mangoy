import AppKit
import SwiftUI
import MangoYCore

/// 单个内容块。**位置与尺寸由 block.frame 决定，拖动只是预览**——
/// 松手时才走 setFrames 命令（一次拖多个块 = 一个 ChangeSet = 一步撤销）。
struct BlockCardView: View {
    @EnvironmentObject private var model: WorkspaceModel
    let block: Block

    @GestureState private var dragOffset: CGSize = .zero
    @State private var resizePreview: Frame?
    @State private var draft: String?
    @State private var hovering = false

    private var zoom: CGFloat { model.zoom }
    private var isSelected: Bool { model.selection.contains(block.id) }
    private var isEditing: Bool { model.editingBlock == block.id && model.canEdit }
    private var displayFrame: Frame { resizePreview ?? block.frame }
    private var canvasSize: Size { model.canvas?.size ?? Size(CanvasDefaults.size) }

    var body: some View {
        content
            .frame(width: max(1, displayFrame.width * zoom), height: max(1, displayFrame.height * zoom))
            .overlay(border)
            .overlay(alignment: .topLeading) { handles }
            .overlay(alignment: .trailing) { connectHandle }
            .position(
                x: (displayFrame.x + displayFrame.width / 2) * zoom,
                y: (displayFrame.y + displayFrame.height / 2) * zoom
            )
            .offset(x: dragOffset.width, y: dragOffset.height)
            .gesture(moveGesture)
            .onTapGesture(count: 2) {
                model.selection = [block.id]
                guard model.canEdit else { return }
                draft = block.text
                model.editingBlock = block.id
            }
            .onTapGesture {
                let extend = NSEvent.modifierFlags.contains(.shift)
                model.select(block.id, extend: extend)
            }
            .onChange(of: model.editingBlock) { _, current in
                if current != block.id { commitDraft() }
            }
            .onExitCommand { model.editingBlock = nil }
            .onHover { hovering = $0 }
    }

    // MARK: - 块菜单

    private var moreMenu: some View {
        Menu {
            Button("查看来源…") {}
                .disabled(true)
                .help("P2 开放：块会带上 Agent 抓取的来源")
            Divider()
            Button("移到未分组") {
                model.apply(.setGroup(blocks: [block.id], group: nil))
            }
            .disabled(block.groupID == nil)
            Button("删除块", role: .destructive) {
                model.selection = [block.id]
                model.deleteSelection()
            }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 10 * zoom))
                .foregroundStyle(.secondary)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .frame(width: 18 * zoom)
        .fixedSize()
    }

    // MARK: - 拉关系

    /// 悬停时右边缘出现连接点，拖到另一个块上松手 → 弹语义标签选择。
    @ViewBuilder
    private var connectHandle: some View {
        if hovering && !isEditing && block.kind != .group {
            Circle()
                .fill(model.linkDrag?.from == block.id ? Color.accentColor : Color.secondary.opacity(0.5))
                .frame(width: 9, height: 9)
                .offset(x: 6)
                .gesture(linkGesture)
                .help("拖到另一个块上建立关系")
        }
    }

    private var linkGesture: some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .named("board"))
            .onChanged { value in
                if model.linkDrag == nil { model.beginLink(from: block.id) }
                model.updateLink(to: CGPoint(x: value.location.x / zoom, y: value.location.y / zoom))
            }
            .onEnded { value in
                if model.linkDrag == nil { model.beginLink(from: block.id) }
                model.endLink(at: CGPoint(x: value.location.x / zoom, y: value.location.y / zoom))
            }
    }

    // MARK: - 内容

    @ViewBuilder
    private var content: some View {
        if block.kind == .group {
            groupContent
        } else {
            VStack(alignment: .leading, spacing: 4 * zoom) {
                HStack(spacing: 4) {
                    Image(systemName: iconName)
                        .font(.system(size: 10 * zoom))
                        .foregroundStyle(.secondary)
                    if let title = block.title, !title.isEmpty {
                        Text(title)
                            .font(.system(size: 12 * zoom, weight: .medium))
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                    if hovering && !isEditing {
                        moreMenu
                    }
                }

                if isEditing {
                    TextEditor(text: textBinding)
                        .font(.system(size: 12 * zoom))
                        .scrollContentBackground(.hidden)
                        .background(Color.clear)
                } else {
                    Text(block.text.isEmpty ? "双击编辑" : block.text)
                        .font(.system(size: 12 * zoom))
                        .foregroundStyle(block.text.isEmpty ? AnyShapeStyle(.tertiary) : AnyShapeStyle(.primary))
                        .lineLimit(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                Spacer(minLength: 0)
            }
            .padding(10 * zoom)
            .background(
                RoundedRectangle(cornerRadius: 8)
                    .fill(Color(nsColor: .controlBackgroundColor))
            )
        }
    }

    private var groupContent: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 4) {
                Image(systemName: "square.on.square.dashed")
                    .font(.system(size: 10 * zoom))
                Text("分组 · \(model.children(of: block.id).count) 块")
                    .font(.system(size: 11 * zoom))
            }
            .foregroundStyle(.secondary)
            Spacer(minLength: 0)
        }
        .padding(8 * zoom)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(
            RoundedRectangle(cornerRadius: 10)
                .fill(Color.secondary.opacity(0.06))
        )
    }

    private var iconName: String {
        switch block.kind {
        case .text: return "text.alignleft"
        case .webSummary: return "globe"
        case .docSummary: return "doc.text"
        case .group: return "square.on.square.dashed"
        }
    }

    private var border: some View {
        RoundedRectangle(cornerRadius: block.kind == .group ? 10 : 8)
            .strokeBorder(
                isSelected ? Color.accentColor : (block.kind == .group ? Color.secondary.opacity(0.25) : Color(nsColor: .separatorColor)),
                style: StrokeStyle(
                    lineWidth: isSelected ? 1.5 : 0.5,
                    dash: block.kind == .group ? [4, 3] : []
                )
            )
    }

    // MARK: - 手柄

    @ViewBuilder
    private var handles: some View {
        if isSelected && !isEditing {
            GeometryReader { geo in
                ForEach(ResizeHandle.allCases) { handle in
                    Rectangle()
                        .fill(Color.accentColor)
                        .frame(width: 7, height: 7)
                        .position(handle.point(in: geo.size))
                        .gesture(resizeGesture(handle))
                }
            }
        }
    }

    private func resizeGesture(_ handle: ResizeHandle) -> some Gesture {
        DragGesture(minimumDistance: 1)
            .onChanged { value in
                let translation = CGSize(
                    width: value.translation.width / zoom,
                    height: value.translation.height / zoom
                )
                resizePreview = handle.applying(translation, to: block.frame, canvas: canvasSize)
            }
            .onEnded { _ in
                if let frame = resizePreview {
                    model.resize(block.id, to: frame)
                }
                resizePreview = nil
            }
    }

    // MARK: - 拖动 / 文本

    private var moveGesture: some Gesture {
        DragGesture(minimumDistance: 3)
            .updating($dragOffset) { value, state, _ in
                state = model.selection.contains(block.id) ? value.translation : .zero
            }
            .onChanged { _ in
                if !model.selection.contains(block.id) {
                    model.selection = [block.id]
                    model.editingBlock = nil
                }
                model.atBoundary = false
            }
            .onEnded { value in
                model.moveSelection(
                    by: CGSize(width: value.translation.width / zoom, height: value.translation.height / zoom)
                )
            }
    }

    private var textBinding: Binding<String> {
        Binding(
            get: { draft ?? block.text },
            set: { draft = $0 }
        )
    }

    private func commitDraft() {
        guard let draft, draft != block.text else {
            self.draft = nil
            return
        }
        model.commitText(draft, for: block.id)
        self.draft = nil
    }
}

/// 8 个缩放手柄的几何与拖拽换算（角改两边、边改一边，最小尺寸与画布边界一起夹）。
enum ResizeHandle: String, CaseIterable, Identifiable {
    case topLeft, top, topRight, right, bottomRight, bottom, bottomLeft, left

    var id: String { rawValue }

    var movesLeft: Bool { self == .topLeft || self == .left || self == .bottomLeft }
    var movesRight: Bool { self == .topRight || self == .right || self == .bottomRight }
    var movesTop: Bool { self == .topLeft || self == .top || self == .topRight }
    var movesBottom: Bool { self == .bottomLeft || self == .bottom || self == .bottomRight }

    func point(in size: CGSize) -> CGPoint {
        let x: CGFloat = movesLeft ? 0 : (movesRight ? size.width : size.width / 2)
        let y: CGFloat = movesTop ? 0 : (movesBottom ? size.height : size.height / 2)
        return CGPoint(x: x, y: y)
    }

    func applying(_ translation: CGSize, to frame: Frame, canvas: Size) -> Frame {
        var x0 = frame.x
        var y0 = frame.y
        var x1 = frame.maxX
        var y1 = frame.maxY

        if movesLeft { x0 += translation.width }
        if movesRight { x1 += translation.width }
        if movesTop { y0 += translation.height }
        if movesBottom { y1 += translation.height }

        // 先保最小尺寸（推的是哪条边就顶住哪条边）
        if x1 - x0 < Frame.minWidth {
            if movesLeft { x0 = x1 - Frame.minWidth } else { x1 = x0 + Frame.minWidth }
        }
        if y1 - y0 < Frame.minHeight {
            if movesTop { y0 = y1 - Frame.minHeight } else { y1 = y0 + Frame.minHeight }
        }

        // 再夹画布边界
        x0 = max(0, x0)
        y0 = max(0, y0)
        x1 = min(canvas.width, x1)
        y1 = min(canvas.height, y1)

        return Frame(x: x0, y: y0, width: max(Frame.minWidth, x1 - x0), height: max(Frame.minHeight, y1 - y0))
            .clamped(to: canvas)
    }
}
