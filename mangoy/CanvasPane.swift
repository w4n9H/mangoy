import AppKit
import SwiftUI
import MangoYCore

/// 中栏：有限画布（D4：2400×1600，块 ≤200，块不能拖出界）。
struct CanvasPane: View {
    @EnvironmentObject private var model: WorkspaceModel
    @State private var panBase: CGSize?
    @State private var tagEditorOpen = false
    @State private var tagDraft = ""
    @State private var renamingTitle = false
    @State private var titleDraft = ""
    @State private var linkIsBidirectional = false
    /// 框选矩形（board 坐标，即已乘过 zoom）
    @State private var marquee: CGRect?
    /// 空格按住 = 平移模式（P1 §7.2：空白拖是框选，空格+拖才是平移）
    @State private var spaceHeld = false
    @State private var keyMonitor: Any?
    @State private var scrollMonitor: Any?
    /// 画布视口在窗口坐标系里的位置（SwiftUI .global，原点左上）——滚轮只在画布里生效
    @State private var paneFrame: CGRect = .zero
    @FocusState private var findFocused: Bool
    /// 画布分享按钮状态（出图中 → 已复制 / 失败 → 1.8s 回落）
    @State private var shareState: CanvasShareState = .idle

    var body: some View {
        GeometryReader { proxy in
            ZStack {
                // 与白板同色：画布铺满视口，边外不出现灰底
                MangoTheme.canvasPaper

                if let canvas = model.canvas {
                    // GeometryReader 让 board 以视口左上角为原点：pan 就是纯平移，
                    // 不用猜 ZStack 的对齐方式（居中/左上差 1200pt，一错就整屏跑偏）。
                    GeometryReader { _ in
                        board(canvas)
                    }
                } else {
                    emptyState
                }

                if model.canvas != nil, model.blocks.isEmpty {
                    // 有画布但没块：统一空态，给下一步（新建文本块 / 双击空白 / 粘链接）
                    EmptyStateView(
                        symbol: "square.badge.plus",
                        title: "这张画布还空着",
                        detail: "双击空白加一个块，或把链接、Markdown 贴进底部输入条",
                        primaryTitle: "新建文本块",
                        primaryAction: {
                            if let canvas = model.canvas {
                                model.addBlock(at: CGPoint(x: canvas.size.width / 2, y: canvas.size.height / 2))
                            }
                        },
                        hint: "⇧⌘T 新建文本块 · 拖块右下角改大小 · 悬停块右边缘拖线连关系"
                    )
                    .padding(18)
                    .background(RoundedRectangle(cornerRadius: MangoTheme.Radius.lg, style: .continuous)
                        .fill(MangoTheme.surface))
                    .overlay(RoundedRectangle(cornerRadius: MangoTheme.Radius.lg, style: .continuous)
                        .strokeBorder(MangoTheme.border, lineWidth: MangoTheme.Metric.hairline))
                    .shadow(color: MangoTheme.shadowFloat,
                            radius: MangoTheme.shadowFloatRadius,
                            y: MangoTheme.shadowFloatY)
                }

                if let pending = model.pendingLink {
                    linkPicker(pending)
                }

                // 缩放/分享/适应胶囊固定右上角：底部居中的输入条（宽屏最宽 720pt）会压住右下角
                VStack {
                    HStack(alignment: .center, spacing: 8) {
                        Spacer()
                        if model.findActive {
                            findBar
                        }
                        shareBar
                        zoomBar
                    }
                    Spacer()
                }
                .padding(12)

                // P2 §6.1：唯一入口，悬浮在画布底部居中；overlay 不改视口
                VStack {
                    Spacer()
                    AgentInputBar()
                }

                if let canvas = model.canvas {
                    VStack {
                        HStack(alignment: .top) {
                            header(canvas)
                            Spacer()
                        }
                        Spacer()
                    }
                    .padding(12)
                }
                #if DEBUG
                PerfFrameProbe()
                    .frame(width: 1, height: 1)
                    .allowsHitTesting(false)
                #endif
            }
            .clipped()
            // `.clipped()` 只裁绘制、不裁命中测试：画布板是 2400×1600 的 Color.clear，
            // 不在这里把命中区收回视口，它会铺满整个窗口把左栏的点击全吃掉。
            .contentShape(Rectangle())
            .simultaneousGesture(magnifyGesture)
            .onAppear {
                model.viewport = proxy.size
                paneFrame = proxy.frame(in: .global)
                fitIfNeeded()
                // P4 §3：从搜索/图谱跳回来时选中并居中那个块（视口尺寸就绪后再算一次坐标）
                model.applyPendingJumpIfNeeded()
                installInputMonitors()
            }
            .onDisappear {
                if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
                if let scrollMonitor { NSEvent.removeMonitor(scrollMonitor) }
                keyMonitor = nil
                scrollMonitor = nil
                model.commitZoomPreview()
            }
            .onChange(of: proxy.size) { _, size in
                model.viewport = size
                paneFrame = proxy.frame(in: .global)
                fitIfNeeded()
            }
            // 换画布必须重新适应：`open()` 只把 needsInitialFit 置 true，没有这个 onChange
            // 就没人消费它 —— 视口还停在上一张画布的 pan 上，新画布的块全在视口外，
            // 点列表看起来"什么都没发生"（boss 报的"画布列表选择不了"就是这个）。
            .onChange(of: model.selectedCanvas) { _, current in
                guard current != nil else { return }
                model.fit()
                model.needsInitialFit = false
            }
        }
    }

    // MARK: - 画布

    private func board(_ canvas: CanvasModel) -> some View {
        let width = canvas.size.width * model.zoom
        let height = canvas.size.height * model.zoom

        let content = ZStack(alignment: .topLeading) {
            // 手势必须放在 ZStack **内部**的第一层：挂到 .background 上时它其实收不到
            // 画布空白处的点击（.background 的内容不参与命中测试，加 contentShape 也不够）。
            Color.clear
                .contentShape(Rectangle())
                .gesture(backgroundGesture)
                // 加块落在**点击处**，不是画布中心：中心已有块时三角重叠、看起来像没反应
                .onTapGesture(count: 2, coordinateSpace: .named("board")) { location in
                    model.addBlock(at: CGPoint(x: location.x / model.zoom, y: location.y / model.zoom))
                }
                .onTapGesture {
                    model.clearSelection()
                    model.selectedRelation = nil
                }

            Rectangle()
                .fill(MangoTheme.canvasPaper)
                .overlay(
                    // 边框平时不画（画布铺满，边界不露）；只有碰到界才亮一下提示
                    Rectangle()
                        .strokeBorder(
                            model.atBoundary ? MangoTheme.accent : Color.clear,
                            lineWidth: 2
                        )
                )
                // 白底只是个色块：别让它参与命中测试，否则下面那层手势一个都收不到
                .allowsHitTesting(false)

            // 关系线在块下面：线压过卡片很难看；块与关系整体是一个 Equatable 子视图，
            // 平移 / 光标等无关状态变化时整棵树原样复用（P6.2）
            CanvasBoardLayer(
                viewportState: model.viewportState,
                model: model,
                canvas: canvas,
                blocks: model.blocks,
                relations: model.relations(),
                zoom: model.zoom,
                selection: model.selection,
                editingBlock: model.editingBlock,
                canEdit: model.canEdit,
                linkDrag: model.linkDrag,
                selectedRelation: model.selectedRelation,
                viewport: model.viewport
            )

            if let rect = marquee {
                Rectangle()
                    .fill(MangoTheme.selected)
                    .overlay(Rectangle().strokeBorder(MangoTheme.accent, lineWidth: 1))
                    .frame(width: rect.width, height: rect.height)
                    .offset(x: rect.minX, y: rect.minY)
                    .allowsHitTesting(false)
            }
        }
        .frame(width: width, height: height, alignment: .topLeading)
        .coordinateSpace(name: "board")

        // P6.2：平移 / 交互缩放只驱动这一层（不经过 CanvasPane 的 body）
        return CanvasViewportTransform(state: model.viewportState, content: content)
    }

    /// 空白处拖 = 框选；按住空格拖 = 平移（P1 §7.2）。
    private var backgroundGesture: some Gesture {
        DragGesture(minimumDistance: 3, coordinateSpace: .named("board"))
            .onChanged { value in
                if spaceHeld {
                    if panBase == nil {
                        if model.isZoomPreviewing { model.commitZoomPreview() }
                        panBase = model.pan
                    }
                    guard let base = panBase else { return }
                    model.pan = CGSize(
                        width: base.width + value.translation.width,
                        height: base.height + value.translation.height
                    )
                } else {
                    let rect = CGRect(
                        x: min(value.startLocation.x, value.location.x),
                        y: min(value.startLocation.y, value.location.y),
                        width: abs(value.location.x - value.startLocation.x),
                        height: abs(value.location.y - value.startLocation.y)
                    )
                    marquee = rect
                }
            }
            .onEnded { _ in
                panBase = nil
                guard let rect = marquee, !spaceHeld else {
                    marquee = nil
                    return
                }
                let canvasRect = CGRect(
                    x: rect.minX / model.zoom,
                    y: rect.minY / model.zoom,
                    width: rect.width / model.zoom,
                    height: rect.height / model.zoom
                )
                model.select(
                    inCanvasRect: canvasRect,
                    extend: NSEvent.modifierFlags.contains(.shift)
                )
                marquee = nil
            }
    }

    private func fitIfNeeded() {
        guard model.needsInitialFit, model.canvas != nil, model.viewport.width > 0 else { return }
        // 设置页「通用 → 打开画布时适应内容」：关掉就一律 100% 打开，不按内容缩。
        if CanvasViewOptions.autoFitOnOpen { model.fit() } else { model.zoomReset() }
        model.needsInitialFit = false
    }

    /// 空格（平移模式）与滚轮（平移/缩放）。
    /// 滚轮没有 SwiftUI 手势，而挂 NSView 截 scrollWheel 会把 mouseDown 一起吃掉（试过，框选直接废掉），
    /// 所以改成窗口级监听 + "鼠标是否在画布视口内"判断，别的一律放行。
    private func installInputMonitors() {
        if keyMonitor == nil {
            // **不吞事件**（return event）：块内编辑时空格还是要能打出来
            keyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp]) { event in
                guard event.keyCode == 49, model.editingBlock == nil else { return event }
                if event.type == .keyDown {
                    if !event.isARepeat { spaceHeld = true }
                } else {
                    spaceHeld = false
                }
                return event
            }
        }
        if scrollMonitor == nil {
            scrollMonitor = NSEvent.addLocalMonitorForEvents(matching: [.scrollWheel]) { event in
                guard let window = event.window, window == NSApp.keyWindow,
                      let content = window.contentView, paneFrame.width > 0
                else { return event }
                // AppKit 窗口坐标原点在左下，SwiftUI 的 .global 在左上
                let flipped = CGPoint(
                    x: event.locationInWindow.x,
                    y: content.bounds.height - event.locationInWindow.y
                )
                guard paneFrame.contains(flipped) else { return event }

                let scale: CGFloat = event.hasPreciseScrollingDeltas ? 1 : 8
                let local = CGPoint(x: flipped.x - paneFrame.minX, y: flipped.y - paneFrame.minY)
                if event.modifierFlags.contains(.command) {
                    model.zoomByPreview(factor: 1 + event.scrollingDeltaY * scale / 900, anchor: local)
                    model.scheduleZoomPreviewCommit()
                } else {
                    // 交互缩放预览还没提交时开始平移：先提交，避免提交公式把平移写回旧值
                    if model.isZoomPreviewing { model.commitZoomPreview() }
                    model.pan = CGSize(
                        width: model.pan.width + event.scrollingDeltaX * scale,
                        height: model.pan.height + event.scrollingDeltaY * scale
                    )
                }
                return nil
            }
        }
    }

    /// P6.2：捏合期间只走显示层缩放预览（不重排 200 块），松手才提交 model.zoom。
    /// 锚点是视口坐标里的捏合起点（手势挂在视口大小的最外层 ZStack 上）。
    private var magnifyGesture: some Gesture {
        MagnifyGesture()
            .onChanged { value in
                let size = model.viewport
                let anchor = CGPoint(x: value.startAnchor.x * size.width, y: value.startAnchor.y * size.height)
                if !model.isZoomPreviewing { model.beginZoomPreview(anchor: anchor) }
                model.setZoomPreview(target: model.zoomPreviewBaseValue * value.magnification)
            }
            .onEnded { _ in model.commitZoomPreview() }
    }

    // MARK: - 关系标签选择

    private func linkPicker(_ pending: PendingLink) -> some View {
        VStack(spacing: 10) {
            Text("这两个块是什么关系？")
                .font(MangoType.section)
                .foregroundStyle(MangoTheme.textPrimary)
            HStack(spacing: 6) {
                ForEach(RelationLabel.allCases, id: \.self) { label in
                    Button(RelationLabelText.short(label)) {
                        model.confirmLink(label: label, bidirectional: linkIsBidirectional)
                    }
                    .help(RelationLabelText.full(label))
                }
            }
            Toggle("双向", isOn: $linkIsBidirectional)
                .toggleStyle(.checkbox)
                .font(MangoType.meta)
            Button("取消") { model.cancelLink() }
                .buttonStyle(.borderless)
                .font(MangoType.meta)
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: MangoTheme.Radius.lg, style: .continuous)
            .fill(MangoTheme.surface))
        .overlay(RoundedRectangle(cornerRadius: MangoTheme.Radius.lg, style: .continuous)
            .strokeBorder(MangoTheme.border, lineWidth: MangoTheme.Metric.hairline))
        .shadow(color: MangoTheme.shadowFloat,
                radius: MangoTheme.shadowFloatRadius,
                y: MangoTheme.shadowFloatY)
    }

    // MARK: - 部件

    // MARK: - 画布内查找

    private var findBar: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(MangoType.ui)
                .foregroundStyle(MangoTheme.textTertiary)
            TextField("在画布内查找", text: $model.findQuery)
                .textFieldStyle(.plain)
                .font(MangoType.body)
                .foregroundStyle(MangoTheme.textPrimary)
                .frame(width: 130)
                .focused($findFocused)
                .onSubmit { model.findStep(1) }
                .onExitCommand { model.closeFind() }
                .onChange(of: model.findQuery) { _, _ in model.refreshFind(reset: true) }
            Text(countLabel)
                .font(MangoType.meta.monospacedDigit())
                .foregroundStyle(MangoTheme.textSecondary)
            Button { model.findStep(-1) } label: {
                Image(systemName: "chevron.up")
                    .font(MangoType.micro)
                    .foregroundStyle(MangoTheme.textSecondary)
            }
            .buttonStyle(.borderless)
            .disabled(model.findMatches.isEmpty)
            Button { model.findStep(1) } label: {
                Image(systemName: "chevron.down")
                    .font(MangoType.micro)
                    .foregroundStyle(MangoTheme.textSecondary)
            }
            .buttonStyle(.borderless)
            .disabled(model.findMatches.isEmpty)
            Button { model.closeFind() } label: {
                Image(systemName: "xmark")
                    .font(MangoType.micro)
                    .foregroundStyle(MangoTheme.textSecondary)
            }
            .buttonStyle(.borderless)
            .help("关闭查找（Esc）")
        }
        .padding(.horizontal, 10)
        .frame(height: 34)
        .background(RoundedRectangle(cornerRadius: MangoTheme.Radius.md, style: .continuous)
            .fill(MangoTheme.surface))
        .overlay(RoundedRectangle(cornerRadius: MangoTheme.Radius.md, style: .continuous)
            .strokeBorder(MangoTheme.border, lineWidth: MangoTheme.Metric.hairline))
        .shadow(color: MangoTheme.shadowFloat,
                radius: MangoTheme.shadowFloatRadius,
                y: MangoTheme.shadowFloatY)
        .onAppear { findFocused = true }
    }

    private var countLabel: String {
        if model.findQuery.trimmingCharacters(in: .whitespaces).isEmpty { return "—" }
        guard !model.findMatches.isEmpty else { return "无" }
        return "\(model.findCursor + 1)/\(model.findMatches.count)"
    }

    private func header(_ canvas: CanvasModel) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text(canvas.title)
                    .font(MangoType.section)
                    .foregroundStyle(MangoTheme.textPrimary)
                    .onTapGesture(count: 2) {
                        titleDraft = canvas.title
                        renamingTitle = true
                    }
                    .help("双击改标题")
                Text("\(Int(canvas.size.width))×\(Int(canvas.size.height))")
                    .font(MangoType.meta)
                    .foregroundStyle(MangoTheme.textSecondary)
                    .monospacedDigit()
                Text("块 \(model.blocks.count)/\(CanvasDefaults.blockLimit)")
                    .font(MangoType.meta)
                    .foregroundStyle(model.blocks.count >= CanvasDefaults.blockWarnAt
                                     ? MangoTheme.warning : MangoTheme.textSecondary)
                    .monospacedDigit()
            }

            HStack(spacing: 6) {
                ForEach(model.store.tags(of: canvas.id)) { tag in
                    HStack(spacing: 3) {
                        Text(tag.name).font(MangoType.micro)
                        Button {
                            model.removeTag(tag.name)
                        } label: {
                            Image(systemName: "xmark").font(MangoType.micro)
                        }
                        .buttonStyle(.plain)
                    }
                    .foregroundStyle(MangoTheme.textSecondary)
                    .padding(.horizontal, 6)
                    .frame(height: 20)
                    .background(Capsule().fill(MangoTheme.inputWell))
                }

                Button {
                    tagDraft = model.store.tags(of: canvas.id).map(\.name).joined(separator: ", ")
                    tagEditorOpen = true
                } label: {
                    HStack(spacing: 2) {
                        Image(systemName: "plus").font(MangoType.micro)
                        Text("标签").font(MangoType.micro)
                    }
                    .foregroundStyle(MangoTheme.textSecondary)
                    .padding(.horizontal, 6)
                    .frame(height: 20)
                    .background(Capsule().strokeBorder(MangoTheme.border, lineWidth: MangoTheme.Metric.hairline))
                }
                .buttonStyle(.plain)
                .popover(isPresented: $tagEditorOpen, arrowEdge: .bottom) {
                    tagEditor
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: MangoTheme.Radius.lg, style: .continuous)
            .fill(MangoTheme.surface.opacity(0.92)))
        .overlay(RoundedRectangle(cornerRadius: MangoTheme.Radius.lg, style: .continuous)
            .strokeBorder(MangoTheme.border, lineWidth: MangoTheme.Metric.hairline))
        .shadow(color: MangoTheme.shadowFloat,
                radius: MangoTheme.shadowFloatRadius,
                y: MangoTheme.shadowFloatY)
        .alert("重命名画布", isPresented: $renamingTitle) {
            TextField("画布名称", text: $titleDraft)
            Button("取消", role: .cancel) {}
            Button("保存") {
                let trimmed = titleDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { return }
                model.rename(canvas.id, to: trimmed)
            }
        } message: {
            Text("标题只影响画布名，不改块内容与关系。")
        }
    }

    private var tagEditor: some View {        VStack(alignment: .leading, spacing: 8) {
            Text("标签（逗号分隔，同名自动复用）")
                .font(MangoType.meta)
                .foregroundStyle(MangoTheme.textSecondary)
            TextField("知识管理, 方法论", text: $tagDraft)
                .textFieldStyle(.plain)
                .font(MangoType.body)
                .padding(.horizontal, MangoTheme.Spacing.space2)
                .frame(width: 220, height: MangoTheme.Metric.controlHeight)
                .background(RoundedRectangle(cornerRadius: MangoTheme.Radius.sm, style: .continuous)
                    .fill(MangoTheme.inputWell))
                .overlay(RoundedRectangle(cornerRadius: MangoTheme.Radius.sm, style: .continuous)
                    .strokeBorder(MangoTheme.border, lineWidth: MangoTheme.Metric.hairline))
                .onSubmit { commitTags() }
            HStack {
                Spacer()
                Button("取消") { tagEditorOpen = false }
                Button("确定") { commitTags() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(12)
    }

    private func commitTags() {
        let names = tagDraft
            .split(whereSeparator: { $0 == "," || $0 == "，" || $0 == " " })
            .map { String($0).trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        model.setTags(names)
        tagEditorOpen = false
    }

    // MARK: - 分享 / 导出图片（对齐 MangoX：点「分享」直接出图进剪贴板）

    private var shareBar: some View {
        HStack(spacing: 0) {
            Button {
                shareCanvasImage()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: shareIcon)
                        .font(MangoType.meta)
                        .frame(width: 12)
                    Text(shareLabel)
                        .font(MangoType.ui)
                        .fontWeight(.medium)
                }
                .foregroundStyle(shareState == .failed
                                 ? MangoTheme.danger : MangoTheme.accentAction)
                .padding(.horizontal, 8)
                .frame(height: 32)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("把整张画布存成图片放进剪贴板（⇧⌘E）")
            Rectangle()
                .fill(MangoTheme.divider)
                .frame(width: MangoTheme.Metric.hairline, height: 14)
            Button {
                model.exportCanvasImage()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "square.and.arrow.down")
                        .font(MangoType.meta)
                        .frame(width: 12)
                    Text("导出 PNG")
                        .font(MangoType.ui)
                }
                .foregroundStyle(MangoTheme.textSecondary)
                .padding(.horizontal, 8)
                .frame(height: 32)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("导出画布图片为 PNG 文件（⌥⌘E）")
        }
        .lineLimit(1)
        .frame(height: 32)
        .background(Capsule().fill(MangoTheme.surface))
        .overlay(Capsule().strokeBorder(MangoTheme.border, lineWidth: MangoTheme.Metric.hairline))
        .shadow(color: MangoTheme.shadowFloat,
                radius: MangoTheme.shadowFloatRadius,
                y: MangoTheme.shadowFloatY)
    }

    private var shareIcon: String {
        switch shareState {
        case .idle: return "photo.on.rectangle"
        case .rendering: return "hourglass"
        case .copied: return "checkmark"
        case .failed: return "exclamationmark.triangle"
        }
    }

    private var shareLabel: String {
        switch shareState {
        case .idle: return "分享"
        case .rendering: return "出图中…"
        case .copied: return "已复制图片"
        case .failed: return "出图失败"
        }
    }

    /// 出图是同步离屏排版（2400×1600 @2x 会占主线程几百毫秒）：先让「出图中…」上屏再算。
    private func shareCanvasImage() {
        guard model.canvas != nil, shareState != .rendering else { return }
        shareState = .rendering
        Task { @MainActor in
            await Task.yield()
            shareState = model.shareCanvasImage() ? .copied : .failed
            // 1.8 秒回常态（同 MangoX）：不回落的话按钮一直挂着上一句结果
            try? await Task.sleep(nanoseconds: 1_800_000_000)
            shareState = .idle
        }
    }

    private var zoomBar: some View {
        HStack(spacing: 8) {
            Button {
                model.zoomByPreview(factor: 1 / 1.25, anchor: nil)
                model.scheduleZoomPreviewCommit(after: 140)
            } label: {
                Image(systemName: "minus.magnifyingglass")
                    .font(MangoType.ui)
                    .foregroundStyle(MangoTheme.textSecondary)
                    .frame(width: 28, height: 28)
            }
            .buttonStyle(.plain)
            .help("缩小")
            ZoomReadout(viewportState: model.viewportState, zoom: model.zoom, font: MangoType.mono(12))
                .frame(width: 42)
            Button {
                model.zoomByPreview(factor: 1.25, anchor: nil)
                model.scheduleZoomPreviewCommit(after: 140)
            } label: {
                Image(systemName: "plus.magnifyingglass")
                    .font(MangoType.ui)
                    .foregroundStyle(MangoTheme.textSecondary)
                    .frame(width: 28, height: 28)
            }
            .buttonStyle(.plain)
            .help("放大")
            Rectangle()
                .fill(MangoTheme.divider)
                .frame(width: MangoTheme.Metric.hairline, height: 14)
            Button("适应") { model.fit() }
                .buttonStyle(.plain)
                .font(MangoType.ui)
                .foregroundStyle(MangoTheme.textSecondary)
                .help("适应内容（⌘0）")
            Button("100%") { model.zoomReset() }
                .buttonStyle(.plain)
                .font(MangoType.ui)
                .foregroundStyle(MangoTheme.textSecondary)
                .help("回到 100%（⌘1）")
            if model.zoom < 0.6 {
                Rectangle()
                    .fill(MangoTheme.divider)
                    .frame(width: MangoTheme.Metric.hairline, height: 14)
                Text("预览态")
                    .font(MangoType.meta)
                    .foregroundStyle(MangoTheme.textTertiary)
                    .help("缩放低于 60% 时块只读；双击块自动回到 100% 编辑")
            }
        }
        .lineLimit(1)
        .padding(.horizontal, 6)
        .frame(height: 32)
        .background(Capsule().fill(MangoTheme.surface))
        .overlay(Capsule().strokeBorder(MangoTheme.border, lineWidth: MangoTheme.Metric.hairline))
        .shadow(color: MangoTheme.shadowFloat,
                radius: MangoTheme.shadowFloatRadius,
                y: MangoTheme.shadowFloatY)
    }

    private var emptyState: some View {
        // P6.3：未选画布 / 还没有画布
        EmptyStateView(
            symbol: "square.and.pencil",
            title: "这里还空着",
            detail: "先建一张画布，或把一段话贴进底部输入条",
            primaryTitle: "新建画布",
            primaryAction: { model.newCanvas() },
            hint: "粘一个链接、选一份 Markdown，或直接说个主题"
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

}

/// P6.2 性能：块 + 关系层整体作为 Equatable 子视图。父视图（CanvasPane / 平移层）
/// 重算时只要这些输入没变，SwiftUI 直接复用上一次的视图树，不再逐块比较与布局。
private struct CanvasBoardContent: View, Equatable {
    let model: WorkspaceModel
    let canvas: CanvasModel
    let blocks: [Block]
    let relations: [Relation]
    let zoom: CGFloat
    let selection: Set<BlockID>
    let editingBlock: BlockID?
    let canEdit: Bool
    let linkDrag: LinkDrag?
    let selectedRelation: RelationID?
    let showsMenu: Bool

    static func == (lhs: CanvasBoardContent, rhs: CanvasBoardContent) -> Bool {
        lhs.canvas == rhs.canvas
            && lhs.blocks == rhs.blocks
            && lhs.relations == rhs.relations
            && lhs.zoom == rhs.zoom
            && lhs.selection == rhs.selection
            && lhs.editingBlock == rhs.editingBlock
            && lhs.canEdit == rhs.canEdit
            && lhs.linkDrag == rhs.linkDrag
            && lhs.selectedRelation == rhs.selectedRelation
            && lhs.showsMenu == rhs.showsMenu
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            RelationLayer(
                model: model,
                blocks: blocks,
                relations: relations,
                zoom: zoom,
                selectedRelation: selectedRelation,
                linkDrag: linkDrag
            )
            ForEach(blocks) { block in
                BlockCardView(
                    model: model,
                    block: block,
                    zoom: zoom,
                    isSelected: selection.contains(block.id),
                    isEditing: editingBlock == block.id && canEdit,
                    canvasSize: canvas.size,
                    isLinkSource: linkDrag?.from == block.id,
                    groupChildCount: block.kind == .group ? model.children(of: block.id).count : 0,
                    showsMenu: showsMenu
                )
                .equatable()
            }
        }
        // 块改用 .offset 摆放后 ZStack 不再被子视图撑满：显式钉成画布大小，
        // 关系层坐标与 drawingGroup 的栅格范围都以它为界。
        .frame(
            width: canvas.size.width * zoom,
            height: canvas.size.height * zoom,
            alignment: .topLeading
        )
    }
}

/// P6.2 性能：画布块层的显示策略。
/// - 总览态（zoom < 60%，块只读"预览态"）：整层 `.drawingGroup()` 缓存成一张栅格，
///   平移 / 缩放只变换图层，不重排 200 块；栅格最大 60% 棋盘尺寸（~1440×960pt @2x）。
/// - 细节态（zoom ≥ 60%）：按视口裁切，只实例化视口 + 80pt 缓冲内的块（100% 时约 40 块）；
///   编辑态不会进 drawingGroup（TextEditor 是 NSView，光栅化会画坏）。
private struct CanvasBoardLayer: View {
    let viewportState: CanvasViewportState
    let model: WorkspaceModel
    let canvas: CanvasModel
    let blocks: [Block]
    let relations: [Relation]
    let zoom: CGFloat
    let selection: Set<BlockID>
    let editingBlock: BlockID?
    let canEdit: Bool
    let linkDrag: LinkDrag?
    let selectedRelation: RelationID?
    let viewport: CGSize

    /// 与 `WorkspaceModel.canEdit` 的只读预览阈值一致（zoom < 0.6 = 预览态）
    static let overviewZoom: CGFloat = 0.6

    var body: some View {
        if zoom < Self.overviewZoom {
            ZStack(alignment: .topLeading) {
                CanvasBoardContent(
                    model: model,
                    canvas: canvas,
                    blocks: blocks,
                    relations: relations,
                    zoom: zoom,
                    selection: selection,
                    editingBlock: editingBlock,
                    canEdit: canEdit,
                    linkDrag: linkDrag,
                    selectedRelation: selectedRelation,
                    showsMenu: false
                )
                .equatable()
                .drawingGroup()
                // 原生 Menu 不能进 Metal 栅格：选中块的菜单单独叠在栅格上面
                ForEach(blocks.filter { selection.contains($0.id) && $0.kind != .group }) { block in
                    BlockMenuOverlay(model: model, block: block, zoom: zoom)
                        .offset(
                            x: (block.frame.x + block.frame.width - 22) * zoom,
                            y: block.frame.y * zoom + 4 * zoom
                        )
                }
            }
        } else {
            CulledBoardLayer(
                cull: viewportState.cull,
                model: model,
                canvas: canvas,
                blocks: blocks,
                relations: relations,
                zoom: zoom,
                selection: selection,
                editingBlock: editingBlock,
                canEdit: canEdit,
                linkDrag: linkDrag,
                selectedRelation: selectedRelation,
                viewport: viewport
            )
        }
    }
}

/// 细节态：观察 pan 做视口裁切（只观察轻量的 cull 状态：平移每帧只走变换层，
/// 累计移动超过半个缓冲（48pt）才重算可见子集）
private struct CulledBoardLayer: View {
    @ObservedObject var cull: CanvasCullState
    let model: WorkspaceModel
    let canvas: CanvasModel
    let blocks: [Block]
    let relations: [Relation]
    let zoom: CGFloat
    let selection: Set<BlockID>
    let editingBlock: BlockID?
    let canEdit: Bool
    let linkDrag: LinkDrag?
    let selectedRelation: RelationID?
    let viewport: CGSize

    /// 视口外缓冲（画布 pt）：块在视口外这么远之内仍保持实例化，进出视口不闪
    private static let cullMargin: CGFloat = 96

    var body: some View {
        let visible = visibleBlocks()
        let visibleIDs = Set(visible.map(\.id))
        // 关系只画两端都可见的：跨屏远处的关系线/标签不参与布局
        let visibleRelations = relations.filter {
            visibleIDs.contains($0.from) && visibleIDs.contains($0.to)
        }
        CanvasBoardContent(
            model: model,
            canvas: canvas,
            blocks: visible,
            relations: visibleRelations,
            zoom: zoom,
            selection: selection,
            editingBlock: editingBlock,
            canEdit: canEdit,
            linkDrag: linkDrag,
            selectedRelation: selectedRelation,
            showsMenu: true
        )
        .equatable()
    }

    private func visibleBlocks() -> [Block] {
        guard zoom > 0, viewport.width > 0, viewport.height > 0 else { return blocks }
        // 裁切用的是"上次裁切锚点"，真实 pan 可能在 ±48pt 内偏移；缓冲 96pt 保证覆盖
        let pan = cull.anchor
        // 交互缩放预览时显示层被 scaleEffect 缩放：缩小时视口在基础坐标里变大，
        // 裁切范围要按同一个变换反推，否则预览缩小时视口边缘的块会缺一块。
        let scale = cull.liveScale
        let boardWidth = canvas.size.width * zoom
        let boardHeight = canvas.size.height * zoom
        let anchor = cull.liveAnchor
        let anchorPt = CGPoint(x: anchor.x * boardWidth, y: anchor.y * boardHeight)
        let safeScale = scale > 0.01 ? scale : 1
        let visibleX = anchorPt.x + (-pan.width - anchorPt.x) / safeScale
        let visibleY = anchorPt.y + (-pan.height - anchorPt.y) / safeScale
        let canvasWidth = viewport.width / safeScale / zoom
        let canvasHeight = viewport.height / safeScale / zoom
        let margin = Self.cullMargin
        let rect = CGRect(
            x: visibleX / zoom - margin,
            y: visibleY / zoom - margin,
            width: canvasWidth + margin * 2,
            height: canvasHeight + margin * 2
        )
        return blocks.filter { block in
            rect.intersects(CGRect(
                x: block.frame.x,
                y: block.frame.y,
                width: block.frame.width,
                height: block.frame.height
            ))
        }
    }
}

/// P6.2 性能：只观察视口变换的轻量层。平移 / 交互缩放时只有这一层重算：
/// 内容按（已提交的）zoom 布局，显示层只做 scaleEffect + offset，不重排 200 块。
private struct CanvasViewportTransform<Content: View>: View {
    @ObservedObject var state: CanvasViewportState
    let content: Content

    var body: some View {
        content
            .scaleEffect(state.liveZoomScale, anchor: state.liveZoomAnchor)
            .offset(state.pan)
    }
}

/// 缩放百分比读数：交互缩放预览时显示目标百分比（不等提交 zoom 才更新）
private struct ZoomReadout: View {
    @ObservedObject var viewportState: CanvasViewportState
    let zoom: CGFloat
    let font: Font

    var body: some View {
        Text("\(Int(((viewportState.liveZoomTarget ?? zoom) * 100).rounded()))%")
            .font(font)
            .foregroundStyle(MangoTheme.textPrimary)
    }
}
