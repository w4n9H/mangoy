import AppKit
import SwiftUI
import MangoYCore

/// 单个内容块。**位置与尺寸由 block.frame 决定，拖动只是预览**——
/// 松手时才走 setFrames 命令（一次拖多个块 = 一个 ChangeSet = 一步撤销）。
struct BlockCardView: View, Equatable {
    /// P6.2：模型以普通引用传入（不观察 @Published），动态值全部由父视图显式传 props，
    /// 再配 `.equatable()`——平移 / 无关状态变化时 200 个块跳过 body。
    let model: WorkspaceModel
    let block: Block
    let zoom: CGFloat
    let isSelected: Bool
    let isEditing: Bool
    let canvasSize: Size
    let isLinkSource: Bool
    let groupChildCount: Int
    /// 总览态（drawingGroup 栅格化）下卡片内的原生 Menu 画不出来（AppKit 控件不能进 Metal 栅格），
    /// 由外层把选中块的菜单单独叠在栅格之上；卡片内只在细节态渲染菜单。
    let showsMenu: Bool
    @Environment(\.colorScheme) private var colorScheme

    @GestureState private var dragOffset: CGSize = .zero
    @State private var resizePreview: Frame?
    @State private var draft: String?
    /// 编辑器焦点：SwiftUI 的 `TextEditor` 不会自动成为第一响应者，必须显式聚焦，
    /// 否则双击后只有个蓝框、打字一个字符都进不去（boss 报的"双击后不能编辑"）。
    @FocusState private var editingFocused: Bool
    @State private var hovering = false
    /// 量出来的内容高度（画布 pt，未乘 zoom）。**视图态**，不是数据。
    @State private var contentHeight: CGFloat = 0
    /// 长文折叠（视图态，不进事件流：重开画布恢复展开，§7.8）
    @State private var expanded = false
    /// 外观弹层（原右栏检查器的一段，P2a UI 改版收进块菜单）
    @State private var showAppearance = false

    private var displayFrame: Frame { resizePreview ?? block.frame }

    static func == (lhs: BlockCardView, rhs: BlockCardView) -> Bool {
        lhs.block == rhs.block
            && lhs.zoom == rhs.zoom
            && lhs.isSelected == rhs.isSelected
            && lhs.isEditing == rhs.isEditing
            && lhs.canvasSize == rhs.canvasSize
            && lhs.isLinkSource == rhs.isLinkSource
            && lhs.groupChildCount == rhs.groupChildCount
            && lhs.showsMenu == rhs.showsMenu
    }

    var body: some View {
        VStack(spacing: 0) {
            content
                .frame(
                    width: max(1, displayFrame.width * zoom),
                    height: max(1, (isFolded ? shownHeight * zoom - barHeight : shownHeight * zoom)),
                    alignment: .topLeading
                )
                .clipped()
                // 裁剪只裁绘制、不裁命中区（§7.2 同类坑）：内容超出行高时溢出部分会吃掉画布的点击
                .contentShape(Rectangle())
            // 折叠条**占位**而不是浮在文字上：浮层会把被切掉的那半行露在条底下
            if isFolded {
                foldBar.frame(height: barHeight)
            }
        }
            .frame(width: max(1, displayFrame.width * zoom), height: max(1, shownHeight * zoom), alignment: .top)
            .overlay(alignment: .bottomTrailing) { collapseChip }
            .overlay { if isGroup { border } }
            .overlay(alignment: .topLeading) { handles }
            .overlay(alignment: .topTrailing) {
                if showsMenu, hovering || isSelected, !isEditing, !isGroup {
                    moreMenu.padding(.top, 4 * zoom).padding(.trailing, 4 * zoom)
                }
            }
            .overlay(alignment: .trailing) { connectHandle }
            .overlay(alignment: .bottomTrailing) { hoverResizeHandle }
            .gesture(moveGesture)
            .onTapGesture(count: 2) {
                model.selection = [block.id]
                guard model.canEdit else { return }
                draft = block.text
                expanded = true
                model.editingBlock = block.id
            }
            .onTapGesture {
                let extend = NSEvent.modifierFlags.contains(.shift)
                model.select(block.id, extend: extend)
            }
            .onExitCommand { model.editingBlock = nil }
            // 新建块是"出生即编辑"（addBlock 同时置 editingBlock），`onChange(of: isEditing)` 不会触发，
            // 不在这里补一次聚焦就只有个蓝框：Esc 不生效、⌘Z 又被 editingBlock 挡住，看着像卡死。
            .onAppear {
                guard isEditing else { return }
                DispatchQueue.main.async { editingFocused = true }
            }
            .onHover { hovering = $0 }
            .popover(isPresented: $showAppearance, arrowEdge: .bottom) {
                BlockAppearancePopover(block: block)
                    .environmentObject(model)
            }
            .onPreferenceChange(BlockContentHeightKey.self) { height in
                guard !isGroup else { return }
                let rounded = height.rounded()
                guard abs(rounded - contentHeight) > 0.5 else { return }
                contentHeight = rounded
                scheduleFit()
            }
            .onChange(of: isEditing) { _, editing in
                if !editing {
                    commitDraft()
                    scheduleFit()
                } else {
                    // 等这一帧把 TextEditor 挂上再聚焦（同一 runloop 里它还不在视图树里，设了也白设）
                    DispatchQueue.main.async { editingFocused = true }
                }
            }
            // P6.2：以前用 `.position`（返回的视图撑满父容器，每张卡在布局里都是整张画布大小），
            // 200 块时一次重排要摆 200 个 2400×1600 的子视图。改成 topLeading 摆放 + `.offset`：
            // 布局尺寸就是卡片自身，平移/裁切后的子集重排便宜一半以上；命中区也只覆盖卡片。
            .offset(
                x: displayFrame.x * zoom + dragOffset.width,
                y: displayFrame.y * zoom + dragOffset.height
            )
    }

    // MARK: - 块菜单

    private var moreMenu: some View {
        Menu {
            Button("查看来源…") {}
                .disabled(true)
                .help("P2 开放：块会带上 Agent 抓取的来源")
            Divider()
            Button("外观…") {
                model.selection = [block.id]
                showAppearance = true
            }
            Divider()
            Button("前移一层") {
                model.selection = [block.id]
                model.bringForward()
            }
            Button("后移一层") {
                model.selection = [block.id]
                model.sendBackward()
            }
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
                .fill(isLinkSource ? MangoTheme.accent : MangoTheme.textMuted.opacity(0.55))
                .frame(width: 9, height: 9)
                // 28×28 命中区（P6 §3.5 B）：视觉圆点仍是 9pt，贴着右边缘，便于抓取
                .frame(width: 28, height: 28, alignment: .trailing)
                .contentShape(Rectangle())
                .offset(x: 5)
                .gesture(linkGesture)
                .help("拖到另一个块上建立关系")
        }
    }

    /// 悬停 / 未选中时右下角的缩放手柄（28×28 命中区，视觉 7pt 方块）。
    @ViewBuilder
    private var hoverResizeHandle: some View {
        if hovering && !isSelected && !isEditing && !isGroup {
            Rectangle()
                .fill(MangoTheme.accent)
                .frame(width: 7, height: 7)
                .frame(width: 28, height: 28, alignment: .bottomTrailing)
                .contentShape(Rectangle())
                .gesture(resizeGesture(.bottomRight))
                .help("拖动改大小")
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

    // MARK: - 内容

    @ViewBuilder
    private var content: some View {
        if isGroup {
            groupContent
        } else {
            VStack(alignment: .leading, spacing: 4 * zoom) {
                // 无标题的纯文本块不占一行 chrome：图标+省略号常驻会让每个块顶上多一条空白，
                // 正是"字少也占一大块"的另一种形态
                if hasHeader { header }
                inner
            }
            .padding(padding)
            .frame(width: max(1, displayFrame.width * zoom), alignment: .topLeading)
            .foregroundStyle(palette.foreground)
            .background(measure)
            .fixedSize(horizontal: false, vertical: true)
            .background(BlockBackground(style: block.style, selected: isSelected, hovering: hovering))
        }
    }

    private var hasHeader: Bool {
        block.kind != .text || !(block.title ?? "").isEmpty
    }

    private var header: some View {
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
        }
    }

    @ViewBuilder
    private var inner: some View {
        if isEditing {
            // 编辑态显示源码（§7.8：不做块内富文本编辑，那是自己写 NSTextView 的活儿）。
            // 底下垫一份不可见渲染，只用来把编辑器撑到真实内容高度。
            draftRender
                .opacity(0)
                .overlay(
                    TextEditor(text: textBinding)
                        .focused($editingFocused)
                        .font(.system(size: fontSize, design: mono ? .monospaced : .default))
                        .scrollContentBackground(.hidden)
                        .background(Color.clear)
                )
        } else if block.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            Text("双击编辑 · 支持 # 标题 / - 列表 / **粗** / 行内代码")
                .font(.system(size: fontSize * 0.92))
                .foregroundStyle(.tertiary)
                .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            MarkdownBlocksView(blocks: model.markdownBlocks(for: block), style: block.style, zoom: zoom)
        }
    }

    /// 编辑时撑高度用：内容换成 draft，且空文本也要有一行，否则编辑器会塌成 0 高
    private var draftRender: some View {
        let text = draft ?? block.text
        let shown = text.isEmpty ? " " : text
        return MarkdownBlocksView(blocks: parse(shown), style: block.style, zoom: zoom)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var groupContent: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 4) {
                Image(systemName: "square.on.square.dashed")
                    .font(.system(size: 10 * zoom))
                Text("分组 · \(groupChildCount) 块")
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

    // MARK: - 尺寸 / 外观

    private var isGroup: Bool { block.kind == .group }
    private var fontSize: CGFloat { BlockAppearance.baseSize(block.style.fontScale, zoom: zoom) }
    private var mono: Bool { BlockAppearance.isMonospaced(block.style.shape) }
    private var palette: BlockAppearance.Palette {
        BlockAppearance.tint(block.style, dark: colorScheme == .dark)
    }
    private var padding: CGFloat { 10 * zoom }

    /// 内容量出来的高度（画布 pt）。没量到之前先用模型里的高度，避免首帧跳到 min。
    private var fullHeight: CGFloat {
        guard contentHeight > 0 else { return displayFrame.height }
        return max(Frame.minHeight, contentHeight)
    }

    private var foldLimit: CGFloat { BlockAppearance.foldHeight(size: fontSize) }
    private var isFolded: Bool { !isGroup && !expanded && !isEditing && fullHeight > foldLimit + 8 }

    private var shownHeight: CGFloat {
        if isGroup { return displayFrame.height }
        if isEditing { return max(displayFrame.height, fullHeight) }
        return isFolded ? foldLimit : fullHeight
    }

    private var hiddenLines: Int {
        max(1, Int(((fullHeight - foldLimit) / (fontSize * 1.45)).rounded(.up)))
    }

    private var barHeight: CGFloat { 18 * zoom }

    private var foldBar: some View {
        Button {
            expanded = true
            scheduleFit()
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "chevron.down").font(.system(size: 9 * zoom, weight: .semibold))
                Text("展开 · 还有 \(hiddenLines) 行").font(.system(size: 10 * zoom))
            }
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(palette.background)
            // 一条发丝线：让"内容在这里被截断"看起来是有意的，而不是块被切了一块
            .overlay(alignment: .top) {
                Rectangle().fill(palette.border).frame(height: 0.5)
            }
        }
        .buttonStyle(.plain)
    }

    /// 展开后收起：做成右下角小胶囊，只在悬停时出现，不占正文版面
    @ViewBuilder
    private var collapseChip: some View {
        if !isGroup, expanded, !isEditing, fullHeight > foldLimit + 8, hovering {
            Button {
                expanded = false
                scheduleFit()
            } label: {
                Text("收起")
                    .font(.system(size: 10 * zoom))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6 * zoom)
                    .padding(.vertical, 2 * zoom)
                    .background(Capsule().fill(palette.background))
                    .overlay(Capsule().strokeBorder(palette.border, lineWidth: 0.5))
            }
            .buttonStyle(.plain)
            .padding(4 * zoom)
        }
    }

    /// 量高度：挂在内层内容上（已含内边距），读到的是**未裁剪**的理想高度。
    private var measure: some View {
        GeometryReader { geo in
            Color.clear.preference(key: BlockContentHeightKey.self, value: geo.size.height / zoom)
        }
    }

    private func parse(_ text: String) -> [MarkdownBlock] {
        MarkdownParser.parse(text)
    }

    /// 落高度：编辑中不写（每敲一个字发一条 setFrames 会把撤销栈冲干净）。
    private func scheduleFit() {
        guard !isEditing else { return }
        let target = isFolded ? foldLimit : fullHeight
        let id = block.id
        let height = target
        DispatchQueue.main.async {
            model.fitHeight(id, height)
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

    private var border: some View {
        RoundedRectangle(cornerRadius: block.kind == .group ? 10 : 8)
            .strokeBorder(
                isSelected ? MangoTheme.accent : (block.kind == .group ? MangoTheme.textMuted.opacity(0.30) : MangoTheme.border),
                style: StrokeStyle(
                    lineWidth: isSelected ? 2 : MangoTheme.Metric.hairline,
                    dash: block.kind == .group ? [4, 3] : []
                )
            )
    }

    // MARK: - 手柄

    /// 文字块高度由内容决定，只给左右手柄（拉高度会被下一次量高弹回去，那种"拉不动"最难受）；
    /// 分组块没有内容，仍是 8 个手柄。
    private var availableHandles: [ResizeHandle] {
        isGroup ? ResizeHandle.allCases : [.left, .right]
    }

    @ViewBuilder
    private var handles: some View {
        if isSelected && !isEditing {
            GeometryReader { geo in
                ForEach(availableHandles) { handle in
                    Rectangle()
                        .fill(MangoTheme.accent)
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

/// 总览态选中块的菜单：`Menu` 是 AppKit 控件，不能进 `drawingGroup()` 栅格，
/// 所以放在栅格外单独叠一层（只对选中块显示；悬停上的 ⋯ 在总览态不显示）。
struct BlockMenuOverlay: View {
    let model: WorkspaceModel
    let block: Block
    let zoom: CGFloat

    @State private var showAppearance = false

    var body: some View {
        Menu {
            Button("查看来源…") {}
                .disabled(true)
                .help("P2 开放：块会带上 Agent 抓取的来源")
            Divider()
            Button("外观…") {
                model.selection = [block.id]
                showAppearance = true
            }
            Divider()
            Button("前移一层") {
                model.selection = [block.id]
                model.bringForward()
            }
            Button("后移一层") {
                model.selection = [block.id]
                model.sendBackward()
            }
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
        .popover(isPresented: $showAppearance, arrowEdge: .bottom) {
            BlockAppearancePopover(block: block)
                .environmentObject(model)
        }
    }
}

/// 量出来的内容高度（画布 pt）。同名值取最大：嵌套渲染时内层也会上报。
struct BlockContentHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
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
