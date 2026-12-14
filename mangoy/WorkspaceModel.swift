import SwiftUI
import MangoYCore

// SwiftUI 里有个 Canvas 视图，和 Core 的 Canvas 重名。
// Core 不改名（领域词就是 canvas），App 侧统一用这个别名，避免每处都写模块前缀。
typealias CanvasModel = MangoYCore.Canvas

/// UI 侧的聚合状态。**块的位置/尺寸/文本一律只存在 CanvasStore 里**（P0/D6）——
/// 这里只放"界面态"：选中、缩放、视口偏移、正在编辑谁。
@MainActor
final class WorkspaceModel: ObservableObject {
    let store: CanvasStore

    /// store 不是 ObservableObject，靠它驱动重绘（每次命令成功后 +1）。
    @Published private(set) var revision = 0
    @Published var selectedCanvas: CanvasID?
    @Published var selection: Set<BlockID> = []
    @Published var editingBlock: BlockID?
    @Published var zoom: CGFloat = 1
    @Published var pan: CGSize = .zero
    @Published var errorMessage: String?
    /// 右栏（检查器 / Agent 位）可整个向右收起——画布是重点，侧栏该让路
    @Published var inspectorVisible = true
    /// 拖动时撞到画布边界 → 画布描边变高亮（P1 §7.2 的"轻提示"）
    @Published var atBoundary = false
    /// 由 CanvasPane 上报，供"适应内容"用
    @Published var viewport: CGSize = .zero
    /// 首次进入画布时自动"适应内容"一次（2400×1600 在 100% 下塞不进任何窗口）
    var needsInitialFit = true

    init(store: CanvasStore = CanvasStore()) {
        self.store = store
        // PRD 03：默认进入最近编辑的画布，而不是空白首页。
        self.selectedCanvas = store.canvases().first?.id
    }

    // MARK: - 读

    var canvas: CanvasModel? { selectedCanvas.flatMap { store.canvas($0) } }
    var blocks: [Block] { selectedCanvas.map { store.blocks(in: $0) } ?? [] }
    var selectedBlocks: [Block] { blocks.filter { selection.contains($0.id) } }

    func zoomIn() { zoom = min(4, zoom * 1.25) }
    func zoomOut() { zoom = max(0.25, zoom / 1.25) }
    func zoomReset() { zoom = 1; pan = .zero }

    func fit() { fitToViewport(viewport) }

    func fitToViewport(_ viewport: CGSize) {
        guard let canvas else { return }
        let scale = min(viewport.width / canvas.size.width, viewport.height / canvas.size.height) * 0.92
        zoom = max(0.25, min(4, scale))
        pan = .zero
    }

    /// 缩放 < 60% 时块进只读预览（小块里的文本光标定位不可用，见 P0 风险表）
    var canEdit: Bool { zoom >= 0.6 }

    // MARK: - 写（全部落到命令层）

    @discardableResult
    func apply(_ command: CanvasCommand) -> UUID? {
        do {
            let result = try store.apply(command)
            revision += 1
            return result.newID
        } catch let error as CommandError {
            errorMessage = error.description
            return nil
        } catch {
            errorMessage = "\(error)"
            return nil
        }
    }

    func newCanvas() {
        let index = store.canvases(includingArchived: true).count + 1
        if let id = apply(.createCanvas(title: "画布 \(index)", size: Size(CanvasDefaults.size))) {
            selectedCanvas = CanvasID(raw: id)
            selection = []
            editingBlock = nil
        }
    }

    func open(_ id: CanvasID) {
        guard selectedCanvas != id else { return }
        selectedCanvas = id
        needsInitialFit = true
        selection = []
        editingBlock = nil
        pan = .zero
        zoom = 1
    }

    func select(_ id: BlockID, extend: Bool) {
        if extend {
            if selection.contains(id) { selection.remove(id) } else { selection.insert(id) }
        } else {
            selection = [id]
        }
        editingBlock = nil
    }

    func clearSelection() {
        selection = []
        editingBlock = nil
    }

    // MARK: - 块操作

    func addBlock(at center: CGPoint) {
        guard let canvas else { return }
        let size = CGSize(width: 320, height: 180)
        let frame = Frame(
            x: center.x - size.width / 2,
            y: center.y - size.height / 2,
            width: size.width,
            height: size.height
        ).clamped(to: canvas.size)
        if let id = apply(.addBlock(canvas: canvas.id, kind: .text, frame: frame, title: nil, text: "", source: nil)) {
            selection = [BlockID(raw: id)]
            editingBlock = BlockID(raw: id)
        }
    }

    /// 整组移动；位移被画布边界夹住（贴边而不是弹回）。
    func moveSelection(by delta: CGSize) {
        guard let canvas, !selectedBlocks.isEmpty else { return }
        let minX = selectedBlocks.map(\.frame.x).min() ?? 0
        let minY = selectedBlocks.map(\.frame.y).min() ?? 0
        let maxX = selectedBlocks.map(\.frame.maxX).max() ?? 0
        let maxY = selectedBlocks.map(\.frame.maxY).max() ?? 0
        let dx = min(max(delta.width, -minX), canvas.size.width - maxX)
        let dy = min(max(delta.height, -minY), canvas.size.height - maxY)
        atBoundary = abs(dx - delta.width) > 0.5 || abs(dy - delta.height) > 0.5
        guard dx != 0 || dy != 0 else { return }
        let updates = selectedBlocks.map { block in
            FrameUpdate(
                id: block.id,
                frame: Frame(
                    x: block.frame.x + dx,
                    y: block.frame.y + dy,
                    width: block.frame.width,
                    height: block.frame.height
                )
            )
        }
        apply(.setFrames(updates))
    }

    func resize(_ id: BlockID, to frame: Frame) {
        guard let canvas else { return }
        apply(.setFrames([FrameUpdate(id: id, frame: frame.clamped(to: canvas.size))]))
    }

    func commitText(_ text: String, for id: BlockID) {
        guard let block = store.block(id), block.text != text else { return }
        apply(.updateBlockText(id, text))
    }

    func deleteSelection() {
        guard !selection.isEmpty else { return }
        apply(.deleteBlocks(Array(selection)))
        selection = []
        editingBlock = nil
    }

    func groupSelection() {
        guard selection.count >= 2 else {
            errorMessage = "至少选中两个块才能编组"
            return
        }
        if let id = apply(.groupBlocks(Array(selection))) {
            selection = [BlockID(raw: id)]
        }
    }

    func ungroupSelection() {
        let groups = selectedBlocks.filter { $0.kind == .group }.map(\.id)
        let targets = groups.isEmpty ? Array(selection) : groups
        for group in targets {
            apply(.setGroup(blocks: children(of: group).map(\.id), group: nil))
        }
    }

    func children(of group: BlockID) -> [Block] {
        blocks.filter { $0.groupID == group }
    }

    // MARK: - 撤销 / 重做

    func undo() {
        guard let canvas else { return }
        _ = try? store.undo(canvas.id)
        finishHistoryStep()
    }

    func redo() {
        guard let canvas else { return }
        _ = try? store.redo(canvas.id)
        finishHistoryStep()
    }

    private func finishHistoryStep() {
        revision += 1
        editingBlock = nil
        selection = selection.filter { store.block($0) != nil }
        atBoundary = false
    }

    var canUndo: Bool { selectedCanvas.map { store.canUndo($0) } ?? false }
    var canRedo: Bool { selectedCanvas.map { store.canRedo($0) } ?? false }
}
