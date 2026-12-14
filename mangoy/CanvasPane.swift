import SwiftUI
import MangoYCore

/// 中栏：有限画布（D4：2400×1600，块 ≤200，块不能拖出界）。
struct CanvasPane: View {
    @EnvironmentObject private var model: WorkspaceModel
    @State private var panBase: CGSize?
    @State private var zoomBase: CGFloat?

    var body: some View {
        GeometryReader { proxy in
            ZStack {
                Color(nsColor: .underPageBackgroundColor)

                if let canvas = model.canvas {
                    board(canvas)
                } else {
                    emptyState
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
                .frame(width: width, height: height)
                .overlay(
                    Rectangle()
                        .strokeBorder(
                            model.atBoundary ? Color.accentColor : Color(nsColor: .separatorColor),
                            lineWidth: model.atBoundary ? 1.5 : 0.5
                        )
                )

            ForEach(model.blocks) { block in
                BlockCardView(block: block)
            }
        }
        .frame(width: width, height: height, alignment: .topLeading)
        .background(
            // 空白处：单击清空选择、双击建块、拖动平移
            Color.clear
                .contentShape(Rectangle())
                .gesture(panGesture)
                .onTapGesture(count: 2) {
                    model.addBlock(at: CGPoint(x: canvas.size.width / 2, y: canvas.size.height / 2))
                }
                .onTapGesture { model.clearSelection() }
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
                model.pan = CGSize(width: base.width + value.translation.width, height: base.height + value.translation.height)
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

    // MARK: - 部件

    private func header(_ canvas: CanvasModel) -> some View {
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
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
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
                .keyboardShortcut("n", modifiers: .command)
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
