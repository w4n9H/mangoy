import SwiftUI
import MangoYCore

/// 中栏：有限画布（D4：2400×1600，块 ≤200，块不能拖出界）。
struct CanvasPane: View {
    @EnvironmentObject private var model: WorkspaceModel
    @State private var panBase: CGSize?
    @State private var zoomBase: CGFloat?
    @State private var tagEditorOpen = false
    @State private var tagDraft = ""
    @State private var linkIsBidirectional = false

    var body: some View {
        GeometryReader { proxy in
            ZStack {
                // 与白板同色：画布铺满视口，边外不出现灰底
                Color(nsColor: .textBackgroundColor)

                if let canvas = model.canvas {
                    // GeometryReader 让 board 以视口左上角为原点：pan 就是纯平移，
                    // 不用猜 ZStack 的对齐方式（居中/左上差 1200pt，一错就整屏跑偏）。
                    GeometryReader { _ in
                        board(canvas)
                    }
                } else {
                    emptyState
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

                if let canvas = model.canvas {
                    VStack {
                        HStack {
                            header(canvas)
                            Spacer()
                        }
                        Spacer()
                    }
                    .padding(12)
                }
            }
            .clipped()
            .onAppear {
                model.viewport = proxy.size
                fitIfNeeded()
            }
            .onChange(of: proxy.size) { _, size in
                model.viewport = size
                fitIfNeeded()
            }
        }
    }

    // MARK: - 画布

    private func board(_ canvas: CanvasModel) -> some View {
        let width = canvas.size.width * model.zoom
        let height = canvas.size.height * model.zoom

        return ZStack(alignment: .topLeading) {
            Rectangle()
                .fill(Color(nsColor: .textBackgroundColor))
                .overlay(
                    // 边框平时不画（画布铺满，边界不露）；只有碰到界才亮一下提示
                    Rectangle()
                        .strokeBorder(
                            model.atBoundary ? Color.accentColor : Color.clear,
                            lineWidth: 1.5
                        )
                )

            // 关系线在块下面：线压过卡片很难看
            RelationLayer(canvasID: canvas.id)

            ForEach(model.blocks) { block in
                BlockCardView(block: block)
            }
        }
        .frame(width: width, height: height, alignment: .topLeading)
        .coordinateSpace(name: "board")
        .background(
            Color.clear
                .contentShape(Rectangle())
                .gesture(panGesture)
                .onTapGesture(count: 2) {
                    model.addBlock(at: CGPoint(x: canvas.size.width / 2, y: canvas.size.height / 2))
                }
                .onTapGesture {
                    model.clearSelection()
                    model.selectedRelation = nil
                }
        )
        .offset(model.pan)
        .simultaneousGesture(magnifyGesture)
    }

    private func fitIfNeeded() {
        guard model.needsInitialFit, model.canvas != nil, model.viewport.width > 0 else { return }
        model.fit()
        model.needsInitialFit = false
    }

    private var panGesture: some Gesture {
        DragGesture(minimumDistance: 3)
            .onChanged { value in
                if panBase == nil { panBase = model.pan }
                guard let base = panBase else { return }
                model.pan = CGSize(
                    width: base.width + value.translation.width,
                    height: base.height + value.translation.height
                )
            }
            .onEnded { _ in panBase = nil }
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
                .font(.system(size: 12, weight: .medium))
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
                .font(.system(size: 11))
            Button("取消") { model.cancelLink() }
                .buttonStyle(.borderless)
                .font(.system(size: 11))
        }
        .padding(14)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.quaternary, lineWidth: 0.5))
        .shadow(color: .black.opacity(0.12), radius: 16, y: 4)
    }

    // MARK: - 部件

    private func header(_ canvas: CanvasModel) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text(canvas.title)
                    .font(.system(size: 13, weight: .medium))
                Text("\(Int(canvas.size.width))×\(Int(canvas.size.height))")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                Text("块 \(model.blocks.count)/\(CanvasDefaults.blockLimit)")
                    .font(.system(size: 11))
                    .foregroundStyle(model.blocks.count >= CanvasDefaults.blockWarnAt ? .orange : .secondary)
            }

            HStack(spacing: 6) {
                ForEach(model.store.tags(of: canvas.id)) { tag in
                    HStack(spacing: 3) {
                        Text(tag.name).font(.system(size: 10))
                        Button {
                            model.removeTag(tag.name)
                        } label: {
                            Image(systemName: "xmark").font(.system(size: 7))
                        }
                        .buttonStyle(.plain)
                    }
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(Color.secondary.opacity(0.12)))
                }

                Button {
                    tagDraft = model.store.tags(of: canvas.id).map(\.name).joined(separator: ", ")
                    tagEditorOpen = true
                } label: {
                    HStack(spacing: 2) {
                        Image(systemName: "plus").font(.system(size: 8))
                        Text("标签").font(.system(size: 10))
                    }
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Capsule().strokeBorder(.quaternary, lineWidth: 0.5))
                }
                .buttonStyle(.plain)
                .popover(isPresented: $tagEditorOpen, arrowEdge: .bottom) {
                    tagEditor
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
    }

    private var tagEditor: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("标签（逗号分隔，同名自动复用）")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
            TextField("知识管理, 方法论", text: $tagDraft)
                .textFieldStyle(.roundedBorder)
                .frame(width: 220)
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
            Button { model.zoomOut() } label: { Image(systemName: "minus.magnifyingglass") }
                .buttonStyle(.borderless)
            Text("\(Int((model.zoom * 100).rounded()))%")
                .font(.system(size: 11).monospacedDigit())
                .frame(width: 42)
            Button { model.zoomIn() } label: { Image(systemName: "plus.magnifyingglass") }
                .buttonStyle(.borderless)
            Divider().frame(height: 14)
            Button("适应") { model.fit() }
                .buttonStyle(.borderless)
                .font(.system(size: 11))
            Button("100%") { model.zoomReset() }
                .buttonStyle(.borderless)
                .font(.system(size: 11))
            if model.zoom < 0.6 {
                Divider().frame(height: 14)
                Text("预览态")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .help("缩放低于 60% 时块只读；双击块自动回到 100% 编辑")
            }
        }
        .lineLimit(1)
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(.regularMaterial, in: Capsule())
    }

    private var emptyState: some View {
        VStack(spacing: 14) {
            Text("从一种输入开始")
                .font(.system(size: 15, weight: .medium))
            HStack(spacing: 10) {
                entry("网页 URL", "link")
                entry("Markdown", "doc.text")
                entry("研究主题", "questionmark.bubble")
            }
            Text("三种入口都在 P2 开放 · 现在可以先建一张空画布，手动加块")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
            Button("新建画布") { model.newCanvas() }
        }
        .padding(28)
    }

    private func entry(_ title: String, _ icon: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: icon).font(.system(size: 12))
            Text(title).font(.system(size: 12))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: 8).strokeBorder(.quaternary))
        .foregroundStyle(.tertiary)
        .help("P2 开放")
    }
}
