import AppKit
import SwiftUI
import MangoYCore

/// 中栏：有限画布（D4：2400×1600，块 ≤200，块不能拖出界）。
struct CanvasPane: View {
    @EnvironmentObject private var model: WorkspaceModel
    @State private var panBase: CGSize?
    @State private var zoomBase: CGFloat?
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
                    // 有画布但没块：这里不该出现 P2 的三入口，只教"怎么手动加第一个块"
                    VStack(spacing: 8) {
                        Text("双击空白处加一个块")
                            .font(MangoType.section)
                            .foregroundStyle(MangoTheme.textPrimary)
                        Text("或按 ⇧⌘T 新建文本块 · 拖块右下角改大小 · 悬停块右边缘拖线连关系")
                            .font(MangoType.meta)
                            .foregroundStyle(MangoTheme.textSecondary)
                    }
                    .padding(18)
                    .background(RoundedRectangle(cornerRadius: MangoTheme.Radius.lg, style: .continuous)
                        .fill(MangoTheme.surface))
                    .overlay(RoundedRectangle(cornerRadius: MangoTheme.Radius.lg, style: .continuous)
                        .strokeBorder(MangoTheme.border, lineWidth: MangoTheme.Metric.hairline))
                    .shadow(color: MangoTheme.shadowFloat,
                            radius: MangoTheme.shadowFloatRadius,
                            y: MangoTheme.shadowFloatY)
                    .allowsHitTesting(false)
                }

                if let pending = model.pendingLink {
                    linkPicker(pending)
                }

                VStack {
                    Spacer()
                    HStack {
                        Spacer()
                        zoomBar
                    }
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
                            if model.findActive {
                                findBar
                            }
                        }
                        Spacer()
                    }
                    .padding(12)
                }
            }
            .clipped()
            // `.clipped()` 只裁绘制、不裁命中测试：画布板是 2400×1600 的 Color.clear，
            // 不在这里把命中区收回视口，它会铺满整个窗口把左栏的点击全吃掉。
            .contentShape(Rectangle())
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

        return ZStack(alignment: .topLeading) {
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

            // 关系线在块下面：线压过卡片很难看
            RelationLayer(canvasID: canvas.id)

            ForEach(model.blocks) { block in
                BlockCardView(block: block)
            }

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
        .offset(model.pan)
        .simultaneousGesture(magnifyGesture)
    }

    /// 空白处拖 = 框选；按住空格拖 = 平移（P1 §7.2）。
    private var backgroundGesture: some Gesture {
        DragGesture(minimumDistance: 3, coordinateSpace: .named("board"))
            .onChanged { value in
                if spaceHeld {
                    if panBase == nil { panBase = model.pan }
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
                    model.zoomBy(factor: 1 + event.scrollingDeltaY * scale / 900, anchor: local)
                } else {
                    model.pan = CGSize(
                        width: model.pan.width + event.scrollingDeltaX * scale,
                        height: model.pan.height + event.scrollingDeltaY * scale
                    )
                }
                return nil
            }
        }
    }

    private var magnifyGesture: some Gesture {
        MagnifyGesture()
            .onChanged { value in
                if zoomBase == nil { zoomBase = model.zoom }
                guard let base = zoomBase else { return }
                model.zoom = min(4, max(0.25, base * value.magnification))
            }
            .onEnded { _ in zoomBase = nil }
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

    private var zoomBar: some View {
        HStack(spacing: 8) {
            Button { model.zoomOut() } label: {
                Image(systemName: "minus.magnifyingglass")
                    .font(MangoType.ui)
                    .foregroundStyle(MangoTheme.textSecondary)
                    .frame(width: 28, height: 28)
            }
            .buttonStyle(.plain)
            .help("缩小")
            Text("\(Int((model.zoom * 100).rounded()))%")
                .font(MangoType.mono(12))
                .foregroundStyle(MangoTheme.textPrimary)
                .frame(width: 42)
            Button { model.zoomIn() } label: {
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
        // P2 §6.1：P1 的三张空态卡被一条输入条取代，这里只留一句指路
        VStack(spacing: 10) {
            Text("从一种输入开始")
                .font(MangoType.title)
                .foregroundStyle(MangoTheme.textPrimary)
            Text("粘一个链接、选一份 Markdown，或直接说个主题")
                .font(MangoType.body)
                .foregroundStyle(MangoTheme.textSecondary)
            Text("↩ 提交 · 生成过程在右栏，落块后一次 ⌘Z 可整轮撤销")
                .font(MangoType.meta)
                .foregroundStyle(MangoTheme.textTertiary)
        }
        .padding(24)
        .allowsHitTesting(false)
    }

}
