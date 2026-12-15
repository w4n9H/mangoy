import AppKit
import SwiftUI
import MangoYCore

// SwiftUI 里有个 Canvas 视图，和 Core 的 Canvas 重名。
// Core 不改名（领域词就是 canvas），App 侧统一用这个别名，避免每处都写模块前缀。
typealias CanvasModel = MangoYCore.Canvas

/// UI 侧的聚合状态。**块的位置/尺寸/文本一律只存在 CanvasStore 里**（P0/D6）——
/// P6.2 性能：画布视口变换状态单独成轻量 ObservableObject。
/// `model.pan` / 预览缩放仍是统一读写口，但改动它只让应用变换的那一层重算——
/// 不触发观察 WorkspaceModel 的整棵树（200 块画布上，每次平移都重算 CanvasPane /
/// RootView 会把帧率压到 ~10fps）。
@MainActor
final class CanvasViewportState: ObservableObject {
    @Published var pan: CGSize = .zero
    /// 交互缩放预览：内容仍按 model.zoom 布局，只有显示层被 scaleEffect（手势结束才提交 zoom）
    @Published var liveZoomScale: CGFloat = 1
    @Published var liveZoomAnchor: UnitPoint = .center
    /// 预览中的目标缩放（缩放百分比标签用）
    @Published var liveZoomTarget: CGFloat?
    /// 细节态视口裁切的观察对象：只在平移累计超过阈值 / 交互缩放变化时发布，
    /// 让裁切层不必跟着每一帧平移重算（平移的每一帧只走显示层变换）
    let cull = CanvasCullState()
}

/// 见 `CanvasViewportState.cull`
@MainActor
final class CanvasCullState: ObservableObject {
    /// 上次裁切时用的 pan（与真实 pan 偏差超过阈值才更新）
    @Published var anchor: CGSize = .zero
    @Published var liveScale: CGFloat = 1
    @Published var liveAnchor: UnitPoint = .center
}

/// UI 侧的聚合状态。**块的位置/尺寸/文本一律只存在 CanvasStore 里**（P0/D6）——
/// 这里只放"界面态"：选中、缩放、视口偏移、正在编辑谁。
@MainActor
final class WorkspaceModel: ObservableObject {
    let store: CanvasStore
    /// P6.3：本地使用指标（只存本机，fire-and-forget，写失败静默）
    let metrics = MetricsStore()
    /// 指标会话关联：一次搜索 / 提问提交对应一个 sessionID
    private var searchSessionID: UUID?
    private var askSessionID: UUID?
    private var lastRecordedSearchQuery = ""

    /// store 不是 ObservableObject，靠它驱动重绘（每次命令成功后 +1）。
    @Published private(set) var revision = 0
    @Published var selectedCanvas: CanvasID?
    @Published var selection: Set<BlockID> = []
    @Published var editingBlock: BlockID?
    @Published var zoom: CGFloat = 1
    let viewportState = CanvasViewportState()
    var pan: CGSize {
        get { viewportState.pan }
        set {
            viewportState.pan = newValue
            // 细节态裁切层只在累计平移超过半个缓冲（96/2）时才重算，其余帧只走变换
            let anchor = viewportState.cull.anchor
            if abs(newValue.width - anchor.width) > 48 || abs(newValue.height - anchor.height) > 48 {
                viewportState.cull.anchor = newValue
            }
        }
    }
    @Published var errorMessage: String?
    /// 右栏（检查器 / Agent 位）可整个向右收起——画布是重点，侧栏该让路
    @Published var inspectorVisible = true
    @Published var selectedRelation: RelationID?
    /// 正在从块的连接点拉线（point 是画布坐标系，不是屏幕坐标）
    @Published var linkDrag: LinkDrag?
    /// 拉到一个块上了，等着选语义标签
    @Published var pendingLink: PendingLink?
    /// 拖动时撞到画布边界 → 画布描边变高亮（P1 §7.2 的"轻提示"）
    @Published var atBoundary = false
    /// 画布内查找（⌘F）。P1 只做标题与正文字符串匹配，分词/模糊留 P4 与 FTS5 一起。
    @Published var findActive = false
    @Published var findQuery = ""
    @Published private(set) var findMatches: [BlockID] = []
    @Published private(set) var findCursor = 0
    /// 由 CanvasPane 上报，供"适应内容"用
    @Published var viewport: CGSize = .zero
    /// 首次进入画布时自动"适应内容"一次（2400×1600 在 100% 下塞不进任何窗口）
    var needsInitialFit = true
    /// P3 §4.4：一轮 Agent 正在改画布 → 画布只读（平移/缩放/选中仍可用）
    @Published var agentRunning = false
    /// P3 §6.3：写盘失败常驻警示（不再 3 秒闪完就消失）；下次写成功自动清掉
    @Published private(set) var persistenceWarning: String?
    /// P4 §3：一级面（画布 / 图谱 / 搜索），不落盘
    @Published var mode: WorkspaceMode = .canvas
    /// P4 §6：搜索面状态
    @Published var searchQuery = ""
    @Published var searchIncludeArchived = false
    @Published var searchTag: TagID?
    @Published private(set) var searchHits: [BlockHit] = []
    @Published private(set) var searchTotal = 0
    @Published private(set) var searchStatus: SearchStatus = .ready
    @Published private(set) var searchRebuilding = false
    @Published var searchCursor = 0
    /// 每次要聚焦搜索框就 +1（SearchPane 监听它）
    @Published var searchFocusToken = 0
    private var searchDebounce: Task<Void, Never>?
    private var pendingJump: BlockID?

    // MARK: - P5.1 提问状态（不落盘）

    /// 库内问答设置（与设置页共用同一个实例）
    let ragSettings: RAGSettingsModel
    private let ragCoordinator: RAGCoordinator
    /// P5.2 开放服务（设置页与退出停止共用同一个实例）
    let serviceController: LocalServiceController
    /// 搜索面页签：搜索 / 提问（各自保留输入）
    @Published var searchTab: SearchTab = .search
    @Published var askQuestion = ""
    @Published private(set) var askPhase: AskPhase = .idle
    /// 本次提问用的配置快照（结果区据此标注「按关键词检索」「相关性筛选已关闭」）
    @Published private(set) var askConfig: RAGConfig = .default
    @Published private(set) var askTagName: String?
    @Published private(set) var askCanvasCount = 0
    private var askTask: Task<Void, Never>?

    // MARK: - P4 §5 图谱面状态（不落盘）

    @Published var graphTag: TagID?
    @Published var graphQuery = ""
    @Published var graphSelected: CanvasID?
    @Published var graphSelectedEdge: GraphEdge?
    @Published private(set) var graphSnapshot = GraphSnapshot(nodes: [], edges: [])
    /// 用户拖过的节点（只在内存，不落盘）
    @Published var graphPinned: [CanvasID: CGPoint] = [:]
    @Published private(set) var graphPositions: [CanvasID: CGPoint] = [:]
    @Published var graphZoom: CGFloat = 1
    @Published var graphPan: CGSize = .zero
    @Published var graphViewport: CGSize = .zero
    @Published var graphNeedsInitialFit = true
    /// 左栏标签段筛选（纯 UI 态，不写事件）
    @Published var libraryTag: TagID?
    /// P6.3：快捷键一览浮层
    @Published var showShortcutSheet = false

    /// P6.3：记一条本地指标（fire-and-forget，不阻塞 UI，写失败静默）
    func recordMetric(_ kind: MetricEvent.Kind, canvasID: CanvasID? = nil,
                      sessionID: UUID? = nil, tab: String? = nil, source: String? = nil) {
        let event = MetricEvent(kind: kind, canvasID: canvasID?.raw.uuidString,
                                sessionID: sessionID, tab: tab, source: source)
        let metrics = self.metrics
        Task { await metrics.record(event) }
    }

    /// P6.2：块正文 Markdown 解析缓存（纯派生值，不进 @Published——避免渲染时反复解析 200 块）
    private var markdownCache: [BlockID: (text: String, blocks: [MarkdownBlock])] = [:]
    func markdownBlocks(for block: Block) -> [MarkdownBlock] {
        if let hit = markdownCache[block.id], hit.text == block.text {
            return hit.blocks
        }
        let parsed = MarkdownParser.parse(block.text)
        markdownCache[block.id] = (block.text, parsed)
        return parsed
    }
    init(store: CanvasStore = CanvasStore()) {
        self.store = store
        let rag = RAGSettingsModel()
        self.ragSettings = rag
        self.ragCoordinator = RAGCoordinator()
        self.serviceController = LocalServiceController(store: store, ragSettings: rag)
        // PRD 03：默认进入最近编辑的画布，而不是空白首页。
        self.selectedCanvas = store.canvases().first?.id
        #if DEBUG
        // 走查用：合成鼠标事件在本机沙箱里进不了窗口，只能靠这个口子把块选中看检查器
        if ProcessInfo.processInfo.environment["MANGOY_DEBUG_SELECT"] == "1",
           let canvas = selectedCanvas, let first = store.blocks(in: canvas).first {
            self.selection = [first.id]
        }
        #endif
        // 启动时的一致性结论必须说出来一次：尤其"从索引恢复"与"索引落后已补齐"，
        // 静默处理等于把数据风险藏起来（P1 §6）。
        if let issue = store.bootIssues.first(where: { issue in
            if case .recoveredFromProjection = issue { return true }
            return false
        }) {
            self.errorMessage = "\(issue) —— 内容已恢复，建议另存一份"
        } else if let error = store.lastPersistenceError {
            self.errorMessage = error
        }
        self.persistenceWarning = store.lastPersistenceError
        // P4 §4.1：启动即对齐索引（版本不符自动重建；坏了只记状态，进搜索面再提示）
        #if DEBUG
        self.searchStatus = PerfProbe.time("prepare-search") { store.prepareSearch() }
        PerfProbe.mark("model-init-done")
        #else
        self.searchStatus = store.prepareSearch()
        #endif
        if let first = selectedCanvas {
            recordMetric(.canvasOpened, canvasID: first, source: "launch")
        }
    }

    // MARK: - 读

    var canvas: CanvasModel? { selectedCanvas.flatMap { store.canvas($0) } }
    var blocks: [Block] { selectedCanvas.map { store.blocks(in: $0) } ?? [] }
    var selectedBlocks: [Block] { blocks.filter { selection.contains($0.id) } }

    func zoomIn() { zoomBy(factor: 1.25) }
    func zoomOut() { zoomBy(factor: 1 / 1.25) }

    /// 连续缩放（按比例，不是按档）。`anchor` 是视口坐标里的锚点：
    /// 鼠标指着的那个画布内容点缩放前后不动，否则 ⌘滚轮会像"甩"画面。
    func zoomBy(factor: CGFloat, anchor: CGPoint? = nil) {
        commitZoomPreview()
        guard zoom > 0, factor > 0 else { return }
        let target = min(4, max(0.25, zoom * factor))
        guard target != zoom else { return }
        if let anchor {
            let canvasPoint = CGPoint(
                x: (anchor.x - pan.width) / zoom,
                y: (anchor.y - pan.height) / zoom
            )
            pan = CGSize(
                width: anchor.x - canvasPoint.x * target,
                height: anchor.y - canvasPoint.y * target
            )
        } else {
            zoomByCentered(factor: factor, target: target)
        }
        zoom = target
    }

    /// 没有锚点时（按钮/快捷键）以视口中心为锚
    private func zoomByCentered(factor: CGFloat, target: CGFloat) {
        guard viewport.width > 0 else { return }
        let anchor = CGPoint(x: viewport.width / 2, y: viewport.height / 2)
        let canvasPoint = CGPoint(
            x: (anchor.x - pan.width) / zoom,
            y: (anchor.y - pan.height) / zoom
        )
        pan = CGSize(
            width: anchor.x - canvasPoint.x * target,
            height: anchor.y - canvasPoint.y * target
        )
    }

    // MARK: - P6.2 交互缩放预览

    /// 手势期间只改显示层 `scaleEffect`（200 块不重排），手势结束再一次性提交 zoom + pan。
    /// 底层内容始终按 `zoom`（手势起点）布局，显示缩放 = 目标 / 基础。
    private var zoomPreviewBase: CGFloat?
    private var zoomPreviewAnchorViewport: CGPoint = .zero
    private var zoomPreviewCanvasPoint: CGPoint = .zero
    private var zoomPreviewTarget: CGFloat = 1
    private var zoomCommitTask: Task<Void, Never>?

    var isZoomPreviewing: Bool { zoomPreviewBase != nil }
    /// 本次预览的基础缩放（未开始预览时就是当前 zoom）
    var zoomPreviewBaseValue: CGFloat { zoomPreviewBase ?? zoom }

    /// 开始一次连续缩放（⌘滚轮 / 捏合）。`anchor` 是视口坐标锚点，nil = 视口中心。
    func beginZoomPreview(anchor: CGPoint?) {
        guard zoomPreviewBase == nil, zoom > 0 else { return }
        let base = zoom
        let point = anchor ?? CGPoint(x: viewport.width / 2, y: viewport.height / 2)
        let canvasPoint = CGPoint(
            x: (point.x - pan.width) / base,
            y: (point.y - pan.height) / base
        )
        zoomPreviewBase = base
        zoomPreviewAnchorViewport = point
        zoomPreviewCanvasPoint = canvasPoint
        zoomPreviewTarget = base
        if let canvas, canvas.size.width > 0, canvas.size.height > 0 {
            let anchor = UnitPoint(
                x: canvasPoint.x / canvas.size.width,
                y: canvasPoint.y / canvas.size.height
            )
            viewportState.liveZoomAnchor = anchor
            viewportState.cull.liveAnchor = anchor
        }
        viewportState.liveZoomScale = 1
        viewportState.liveZoomTarget = base
    }

    /// 设置本次预览的目标缩放（绝对值，画布 zoom 单位）
    func setZoomPreview(target: CGFloat) {
        guard let base = zoomPreviewBase, base > 0 else { return }
        let clamped = min(4, max(0.25, target))
        zoomPreviewTarget = clamped
        viewportState.liveZoomTarget = clamped
        viewportState.liveZoomScale = clamped / base
        viewportState.cull.liveScale = clamped / base
    }

    /// 递增缩放（⌘滚轮每格）：首次调用自动开始预览
    func zoomByPreview(factor: CGFloat, anchor: CGPoint?) {
        guard factor > 0 else { return }
        if zoomPreviewBase == nil { beginZoomPreview(anchor: anchor) }
        setZoomPreview(target: zoomPreviewTarget * factor)
    }

    /// 滚轮等连续事件停下来后再提交（约 180ms 无新事件）
    func scheduleZoomPreviewCommit(after milliseconds: Int = 180) {
        zoomCommitTask?.cancel()
        zoomCommitTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(milliseconds))
            guard !Task.isCancelled else { return }
            self?.commitZoomPreview()
        }
    }

    /// 提交预览：一次性写回 zoom + pan（锚点处内容不动），清掉显示层变换
    func commitZoomPreview() {
        zoomCommitTask?.cancel()
        zoomCommitTask = nil
        guard zoomPreviewBase != nil else { return }
        let target = zoomPreviewTarget
        zoomPreviewBase = nil
        viewportState.liveZoomTarget = nil
        if target != zoom {
            pan = CGSize(
                width: zoomPreviewAnchorViewport.x - zoomPreviewCanvasPoint.x * target,
                height: zoomPreviewAnchorViewport.y - zoomPreviewCanvasPoint.y * target
            )
            zoom = target
        }
        viewportState.liveZoomScale = 1
        viewportState.liveZoomAnchor = .center
        viewportState.cull.liveScale = 1
        viewportState.cull.liveAnchor = .center
    }

    /// 100% 且对准内容——否则 ⌘1 后落在画布左上角的空白区，像内容丢了
    func zoomReset() {
        commitZoomPreview()
        zoom = 1
        centerContent()
    }

    /// 所有块的包围盒（画布坐标）；空画布为 nil
    var contentBounds: CGRect? {
        let rect = blocks.reduce(CGRect.null) { rect, block in
            rect.union(CGRect(
                x: block.frame.x,
                y: block.frame.y,
                width: block.frame.width,
                height: block.frame.height
            ))
        }
        return rect.isNull ? nil : rect
    }

    /// 按当前 zoom 把内容中心摆到视口中心。
    /// board 左上角即视口左上角（CanvasPane 用 GeometryReader 钉住），所以只需一次平移。
    func centerContent() {
        let center = contentBounds.map { CGPoint(x: $0.midX, y: $0.midY) }
            ?? CGPoint(x: (canvas?.size.width ?? 0) / 2, y: (canvas?.size.height ?? 0) / 2)
        pan = CGSize(
            width: viewport.width / 2 - center.x * zoom,
            height: viewport.height / 2 - center.y * zoom
        )
    }

    func fit() { fitToViewport(viewport) }

    func fitToViewport(_ viewport: CGSize) {
        commitZoomPreview()
        guard let canvas, viewport.width > 0, viewport.height > 0 else { return }

        // 按**内容范围**适应，不是按整张 2400×1600 适应 —— 后者会把四个块塞进 41% 的缩略图。
        // 内容铺满视口后，白板本身仍大于视口，于是画布天然平铺、四周不露底。
        guard let content = contentBounds else {
            // 空画布没有"内容"可适应：直接 100%，画布中心对准视口中心。
            // （按 2400×1600 装进视口会得到 33% + "预览态"，新画布一开就是只读，很怪）
            zoom = 1
            pan = CGSize(
                width: (viewport.width - canvas.size.width) / 2,
                height: (viewport.height - canvas.size.height) / 2
            )
            return
        }

        let padding: CGFloat = 48
        let target = content.insetBy(dx: -padding, dy: -padding)
        let scale = min(viewport.width / target.width, viewport.height / target.height)
        zoom = max(0.25, min(1, scale)) // 内容本来就不大时不放大超过 100%
        centerContent()
    }

    /// 缩放 < 60% 时块进只读预览（小块里的文本光标定位不可用，见 P0 风险表）；
    /// 一轮 Agent 在跑时也冻结（单写者：保证它那条 cs 始终在撤销栈顶，失败才一定撤得回）
    var canEdit: Bool { zoom >= 0.6 && !agentRunning }

    // MARK: - 写（全部落到命令层）

    @discardableResult
    func apply(_ command: CanvasCommand) -> UUID? {
        if agentRunning {
            flash("它正在改画布，等这一轮结束（可点停止）")
            return nil
        }
        do {
            let result = try store.apply(command)
            revision += 1
            // 提示不能丢：块数到 180、正文被截断、尺寸被夹都靠它说话
            if let notice = result.notices.first {
                flash(notice.description)
            }
            syncPersistence()
            return result.newID
        } catch let error as CommandError {
            errorMessage = error.description
            return nil
        } catch {
            errorMessage = "\(error)"
            return nil
        }
    }

    /// 把 store 的落盘结论同步成常驻警示（成功一次就自动消失）
    func syncPersistence() {
        persistenceWarning = store.lastPersistenceError
    }

    // MARK: - 一次性提示（3 秒自动消失，不打断操作）

    @Published var noticeMessage: String?
    private var noticeTask: Task<Void, Never>?

    /// 生成后的**量高收集器**（P2 §3.4）：设了它，`fitHeight` 只上报、不改 frame ——
    /// 第二趟要收齐所有块再 `一次 setFrames`，逐块写回会把一整轮拆成十几个撤销步。
    var measureSink: ((BlockID, CGFloat) -> Void)?

    // MARK: - Agent 一轮（P2 §5.2：一个 ChangeSet、一次撤销）

    @discardableResult
    func applyTurn(origin: Origin = .human,
                   intent: String? = nil,
                   _ build: (TurnBuilder) throws -> Void) -> ApplyResult? {
        do {
            let result = try store.applyTurn(origin: origin, intent: intent, build)
            revision += 1
            if let notice = result.notices.first { flash(notice.description) }
            syncPersistence()
            return result
        } catch let error as CommandError {
            errorMessage = error.description
            return nil
        } catch {
            errorMessage = "\(error)"
            return nil
        }
    }

    /// 第二趟（量高后的 `setFrames`）追加进同一个 ChangeSet；这一轮已被撤销就返回 false。
    @discardableResult
    func continueTurn(_ changeSet: UUID, canvas: CanvasID,
                      origin: Origin = .human, intent: String? = nil,
                      _ build: (TurnBuilder) throws -> Void) -> Bool {
        do {
            let result = try store.continueTurn(changeSet, canvasID: canvas,
                                                origin: origin, intent: intent, build)
            if result != nil { revision += 1 }
            syncPersistence()
            return result != nil
        } catch let error as CommandError {
            errorMessage = error.description
            return false
        } catch {
            errorMessage = "\(error)"
            return false
        }
    }

    func flash(_ text: String) {
        guard !text.isEmpty else { return }
        noticeMessage = text
        noticeTask?.cancel()
        noticeTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled else { return }
            self?.noticeMessage = nil
        }
    }

    /// P2a：按 ChangeSet 整组撤回（编辑 loop 失败/取消时用）。只有它在撤销栈顶才生效。
    @discardableResult
    func undo(changeSet: UUID, canvas: CanvasID) -> Bool {
        do {
            guard try store.undo(target: changeSet, canvasID: canvas) != nil else { return false }
            revision += 1
            editingBlock = nil
            selection = selection.filter { store.block($0) != nil }
            atBoundary = false
            syncPersistence()
            return true
        } catch {
            errorMessage = "\(error)"
            return false
        }
    }

    func newCanvas() {
        let index = store.canvases(includingArchived: true).count + 1
        // 尺寸档由设置页「通用 → 新建画布尺寸」定（`CanvasSizePreset`），只影响新建；
        // 已有画布的事件流里各自带着自己的尺寸。
        if let id = apply(.createCanvas(title: "画布 \(index)", size: Size(CanvasSizePreset.current.size))) {
            selectedCanvas = CanvasID(raw: id)
            needsInitialFit = true
            selection = []
            editingBlock = nil
            recordMetric(.canvasCreated, canvasID: CanvasID(raw: id), source: "library")
        }
    }

    func open(_ id: CanvasID, source: String = "library") {
        guard selectedCanvas != id else { return }
        selectedCanvas = id
        needsInitialFit = true
        selection = []
        editingBlock = nil
        pan = .zero
        zoom = 1
        recordMetric(.canvasOpened, canvasID: id, source: source)
    }

    func select(_ id: BlockID, extend: Bool) {
        if extend {
            if selection.contains(id) { selection.remove(id) } else { selection.insert(id) }
        } else {
            selection = [id]
        }
        editingBlock = nil
    }

    /// 框选：与矩形相交就算选中（不用完全包住——包住的要求在拖小块时很别扭）。
    func select(inCanvasRect rect: CGRect, extend: Bool) {
        let hits = blocks
            .filter { block in
                CGRect(
                    x: block.frame.x, y: block.frame.y,
                    width: block.frame.width, height: block.frame.height
                ).intersects(rect)
            }
            .map(\.id)
        if extend {
            selection.formUnion(hits)
        } else {
            selection = Set(hits)
        }
        editingBlock = nil
        selectedRelation = nil
    }

    func selectAll() {
        guard !blocks.isEmpty else { return }
        selection = Set(blocks.map(\.id))
        editingBlock = nil
    }

    // MARK: - P4 导航 / 全局搜索

    func setMode(_ next: WorkspaceMode) {
        guard mode != next else { return }
        mode = next
        switch next {
        case .search:
            searchStatus = store.prepareSearch()
            refreshSearch(resetCursor: true)
            searchFocusToken += 1
        case .graph:
            refreshGraph(resetFit: true)
        case .canvas:
            break
        }
    }

    func openGlobalSearch() {
        if mode == .search {
            searchFocusToken += 1
        } else {
            setMode(.search)
        }
    }

    var currentSearchScope: SearchScope {
        SearchScope(includeArchived: searchIncludeArchived, tag: searchTag)
    }

    func scheduleSearch() {
        searchDebounce?.cancel()
        searchDebounce = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled else { return }
            self?.refreshSearch(resetCursor: true)
        }
    }

    func refreshSearch(resetCursor: Bool = true) {
        let keyword = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !keyword.isEmpty else {
            searchHits = []
            searchTotal = 0
            searchCursor = 0
            lastRecordedSearchQuery = ""
            searchSessionID = nil
            return
        }
        if keyword != lastRecordedSearchQuery {
            lastRecordedSearchQuery = keyword
            let session = UUID()
            searchSessionID = session
            recordMetric(.searchSubmitted, sessionID: session, tab: "search", source: "search")
        }
        let scope = currentSearchScope
        #if DEBUG
        let measured = PerfProbe.time("search", "len=\(keyword.count)") { () -> ([BlockHit], Int) in
            let hits = store.search(keyword, scope: scope, limit: 50)
            let total = store.searchCount(keyword, scope: scope)
            return (hits, total)
        }
        searchHits = measured.0
        searchTotal = measured.1
        #else
        searchHits = store.search(keyword, scope: scope, limit: 50)
        searchTotal = store.searchCount(keyword, scope: scope)
        #endif
        if resetCursor { searchCursor = 0 }
        searchCursor = searchHits.isEmpty ? 0 : min(searchCursor, searchHits.count - 1)
    }

    func setSearchIncludeArchived(_ value: Bool) {
        if isAskInProgress { cancelAsk() }
        searchIncludeArchived = value
        refreshSearch(resetCursor: true)
    }

    func toggleSearchTag(_ id: TagID) {
        if isAskInProgress { cancelAsk() }
        searchTag = (searchTag == id) ? nil : id
        refreshSearch(resetCursor: true)
    }

    // MARK: - P5.1 提问

    var isAskInProgress: Bool {
        switch askPhase {
        case .retrieving, .answering: return true
        default: return false
        }
    }

    /// 应用内提问范围：复用搜索面的范围条（含归档 + 单标签筛选）
    var currentAskScope: AskScope {
        AskScope(includeArchived: searchIncludeArchived, tags: searchTag.map { Set([$0]) })
    }

    /// 提问范围可选的标签（与搜索面同一口径）
    func askScopeOptions() -> [(tag: Tag, count: Int)] {
        tagOptions(includeArchived: searchIncludeArchived)
    }

    /// 当前范围里允许读取的画布数（进度文案「从 N 张画布里找…」）
    func askAllowedCanvasCount(for scope: AskScope) -> Int {
        var allowed = store.canvases(includingArchived: scope.includeArchived)
        if let tags = scope.tags {
            if tags.isEmpty { return 0 }
            allowed = allowed.filter { canvas in
                store.tags(of: canvas.id).contains { tags.contains($0.id) }
            }
        }
        if let single = scope.canvas {
            allowed = allowed.filter { $0.id == single }
        }
        return allowed.count
    }

    /// 提交提问：取配置快照 → 走 `RAGCoordinator`；取消上一次 Task。
    /// 结果只留内存（不写事件流、不新建画布）。
    func submitAsk() {
        let trimmed = askQuestion.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let session = UUID()
        askSessionID = session
        recordMetric(.searchSubmitted, sessionID: session, tab: "ask", source: "ask")
        askTask?.cancel()
        let scope = currentAskScope
        let snapshot = ragSettings.config.clamped()
        askConfig = snapshot
        askTagName = searchTag.flatMap { store.state.tags[$0]?.name }
        askCanvasCount = askAllowedCanvasCount(for: scope)
        askPhase = .retrieving
        askTask = Task { [weak self] in
            guard let self else { return }
            do {
                let answer = try await self.ragCoordinator.ask(
                    question: trimmed,
                    scope: scope,
                    config: snapshot,
                    in: self.store
                ) { phase in
                    if phase == .answering { self.askPhase = .answering }
                }
                guard !Task.isCancelled else { return }
                self.askPhase = .done(answer)
            } catch {
                guard !Task.isCancelled else { return }
                if let rag = error as? RAGError {
                    self.askPhase = rag == .cancelled ? .idle : .failed(rag.errorDescription ?? "提问没有完成")
                } else if error is CancellationError {
                    self.askPhase = .idle
                } else {
                    self.askPhase = .failed(error.localizedDescription)
                }
            }
            self.askTask = nil
        }
    }

    /// 取消进行中的提问：立即回 idle，输入保留
    func cancelAsk() {
        askTask?.cancel()
        askTask = nil
        if isAskInProgress { askPhase = .idle }
    }

    /// 清空提问与结果（Esc / 切范围后重置用）
    func resetAsk() {
        cancelAsk()
        askQuestion = ""
        askPhase = .idle
    }

    func searchDidChangeRevision() {
        if mode == .search { refreshSearch(resetCursor: false) }
    }

    /// 画布内容变了（含撤销/重做/删画布/改标签/改关联）：当前只读面跟着刷新
    func didChangeRevision() {
        if mode == .search { refreshSearch(resetCursor: false) }
        if mode == .graph { refreshGraph() }
    }

    func moveSearchCursor(_ delta: Int) {
        guard !searchHits.isEmpty else { return }
        let count = searchHits.count
        searchCursor = ((searchCursor + delta) % count + count) % count
    }

    func openSearchHit(at index: Int? = nil) {
        let target = index ?? searchCursor
        guard searchHits.indices.contains(target) else { return }
        let hit = searchHits[target]
        jump(to: hit.block, on: hit.canvas)
    }

    func rebuildSearchIndex() {
        guard !searchRebuilding else { return }
        searchRebuilding = true
        searchStatus = store.rebuildSearch()
        searchRebuilding = false
        refreshSearch(resetCursor: true)
    }

    /// 搜索面标签 chips：只列当前范围里有画布在用的标签
    func searchTagOptions() -> [(tag: Tag, count: Int)] {
        tagOptions(includeArchived: searchIncludeArchived)
    }

    /// 标签清单 + 使用它的画布数（搜索/图谱/左栏共用同一口径）
    func tagOptions(includeArchived: Bool = false) -> [(tag: Tag, count: Int)] {
        var counts: [TagID: Int] = [:]
        for canvas in store.canvases(includingArchived: includeArchived) {
            for tag in store.tags(of: canvas.id) { counts[tag.id, default: 0] += 1 }
        }
        return counts.compactMap { id, count in
            store.state.tags[id].map { ($0, count) }
        }.sorted { $0.0.name < $1.0.name }
    }

    // MARK: - P4 §5 图谱面

    var currentGraphScope: GraphScope {
        GraphScope(tag: graphTag, archived: false, titleQuery: graphQuery)
    }

    /// 重算快照 + 布局。`resetFit`：过滤范围/重新排布后让视口重新适应一次。
    func refreshGraph(resetFit: Bool = false) {
        #if DEBUG
        let snapshot = PerfProbe.time("graph-snapshot") {
            CanvasGraph.snapshot(store: store, scope: currentGraphScope)
        }
        #else
        let snapshot = CanvasGraph.snapshot(store: store, scope: currentGraphScope)
        #endif
        graphSnapshot = snapshot
        let known = Set(store.canvases(includingArchived: true).map(\.id))
        graphPinned = graphPinned.filter { known.contains($0.key) }
        #if DEBUG
        graphPositions = PerfProbe.time("graph-layout", "nodes=\(snapshot.nodes.count) edges=\(snapshot.edges.count)") {
            CanvasGraph.layout(snapshot, pinned: graphPinned)
        }
        #else
        graphPositions = CanvasGraph.layout(snapshot, pinned: graphPinned)
        #endif
        let visible = Set(snapshot.nodes.map(\.canvas))
        if let selected = graphSelected, !visible.contains(selected) {
            graphSelected = nil
        }
        if let selected = graphSelectedEdge, !snapshot.edges.contains(selected) {
            graphSelectedEdge = snapshot.edges.first { $0.id == selected.id }
        }
        if resetFit { graphNeedsInitialFit = true }
    }

    func toggleGraphTag(_ id: TagID) {
        graphTag = (graphTag == id) ? nil : id
        refreshGraph(resetFit: true)
    }

    func setGraphQuery(_ text: String) {
        guard graphQuery != text else { return }
        graphQuery = text
        refreshGraph(resetFit: true)
    }

    func selectGraphNode(_ canvas: CanvasID?) {
        graphSelected = canvas
        graphSelectedEdge = nil
    }

    func selectGraphEdge(_ edge: GraphEdge?) {
        graphSelectedEdge = edge
        if edge != nil { graphSelected = nil }
    }

    func pinGraphNode(_ canvas: CanvasID, at point: CGPoint) {
        graphPinned[canvas] = point
        refreshGraph()
    }

    func resetGraphLayout() {
        graphPinned = [:]
        refreshGraph(resetFit: true)
    }

    /// 摘要卡「打开这张画布 →」/ 双击节点：切回画布面并适应内容一次
    func openFromGraph(_ canvas: CanvasID) {
        if selectedCanvas != canvas {
            open(canvas, source: "graph")
        } else {
            recordMetric(.canvasOpened, canvasID: canvas, source: "graph")
            selection = []
            editingBlock = nil
            pan = .zero
            zoom = 1
        }
        needsInitialFit = true
        mode = .canvas
    }

    func linkCanvases(from: CanvasID, to: CanvasID, label: RelationLabel, bidirectional: Bool) {
        guard apply(.linkCanvases(from: from, to: to, label: label, bidirectional: bidirectional)) != nil else { return }
        refreshGraph()
    }

    func unlinkCanvases(_ id: CanvasLinkID) {
        guard apply(.unlinkCanvases(id)) != nil else { return }
        if case .explicit(let link) = graphSelectedEdge?.kind, link.id == id {
            graphSelectedEdge = nil
        }
        refreshGraph()
    }

    /// 图谱面按 Delete：只删选中的显式关联（共享标签是派生的，不能删）
    func deleteGraphSelection() {
        guard let edge = graphSelectedEdge else { return }
        if case .explicit(let link) = edge.kind {
            unlinkCanvases(link.id)
        }
    }

    func graphLinkCount(for canvas: CanvasID) -> Int {
        graphSnapshot.edges.filter {
            $0.isExplicit && ($0.from == canvas || $0.to == canvas)
        }.count
    }

    var indexedBlockCount: Int { store.state.blocks.count }

    /// 从搜索结果跳回块（P4 §3）：切回画布面 → 打开画布 → 选中 → 居中。
    /// 不写画布（选中/平移是界面态），所以运行中也能跳。
    func jump(to block: BlockID, on canvas: CanvasID) {
        guard store.block(block) != nil else {
            flash("这条内容已经不在画布上了，正在刷新结果")
            refreshSearch(resetCursor: false)
            return
        }
        let tab = searchTab == .ask ? "ask" : "search"
        recordMetric(.resultOpened, canvasID: canvas,
                     sessionID: tab == "ask" ? askSessionID : searchSessionID,
                     tab: tab, source: tab)
        pendingJump = block
        mode = .canvas
        if selectedCanvas != canvas { open(canvas, source: tab) }
        needsInitialFit = false
        zoom = max(zoom, 1)
        selection = [block]
        editingBlock = nil
        selectedRelation = nil
        centerOn(block)
    }

    /// CanvasPane 出现/视口就绪后补做一次居中（切面回来视口尺寸刚更新时坐标才对）
    func applyPendingJumpIfNeeded() {
        guard let block = pendingJump else { return }
        pendingJump = nil
        guard store.block(block) != nil else { return }
        zoom = max(zoom, 1)
        selection = [block]
        centerOn(block)
    }

    // MARK: - 画布内查找

    func openFind() {
        guard canvas != nil else { return }
        findActive = true
        refreshFind(reset: true)
    }

    func closeFind() {
        findActive = false
        findQuery = ""
        findMatches = []
        findCursor = 0
    }

    func refreshFind(reset: Bool = false) {
        let keyword = findQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !keyword.isEmpty else {
            findMatches = []
            findCursor = 0
            return
        }
        findMatches = blocks.filter { block in
            (block.title ?? "").localizedCaseInsensitiveContains(keyword)
                || block.text.localizedCaseInsensitiveContains(keyword)
        }.map(\.id)
        if reset { findCursor = 0 }
        findCursor = findMatches.isEmpty ? 0 : min(findCursor, findMatches.count - 1)
        focusCurrentMatch()
    }

    func findStep(_ delta: Int) {
        guard !findMatches.isEmpty else { return }
        let count = findMatches.count
        findCursor = ((findCursor + delta) % count + count) % count
        focusCurrentMatch()
    }

    private func focusCurrentMatch() {
        guard findMatches.indices.contains(findCursor) else { return }
        let id = findMatches[findCursor]
        selection = [id]
        editingBlock = nil
        selectedRelation = nil
        centerOn(id)
    }

    /// 把某个块摆到视口中心（⌘F 命中后跳过去）
    func centerOn(_ blockID: BlockID) {
        guard let block = block(blockID) else { return }
        pan = CGSize(
            width: viewport.width / 2 - (block.frame.x + block.frame.width / 2) * zoom,
            height: viewport.height / 2 - (block.frame.y + block.frame.height / 2) * zoom
        )
    }

    func clearSelection() {
        selection = []
        editingBlock = nil
    }

    // MARK: - 块操作

    func addBlock(at center: CGPoint) {
        guard let canvas else { return }
        // 新块按"一行字 + 内边距"起，随后由内容量出真实高度（§7.8 第 1 条）。
        // 固定 320×180 就是 boss 说的"一句话占一大块、大片留白"。
        let size = CGSize(width: 320, height: Frame.minHeight)
        let frame = Frame(
            x: center.x - size.width / 2,
            y: center.y - size.height / 2,
            width: size.width,
            height: size.height
        ).clamped(to: canvas.size)
        if let id = apply(.addBlock(canvas: canvas.id, kind: .text, frame: frame, title: nil, text: "", source: nil)) {
            selection = [BlockID(raw: id)]
            editingBlock = BlockID(raw: id)
            // 180 块的告警只报一次：跨过去那一刻说一句，之后每次加块都念就成了噪音
            if blocks.count == CanvasDefaults.blockWarnAt {
                flash("画布块数到 \(CanvasDefaults.blockWarnAt) 了（上限 \(CanvasDefaults.blockLimit)），再往上会明显变慢")
            }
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

    /// 内容量出来的高度落成一次 setFrames。**只有变化 > 2pt 才写**：
    /// 亚像素抖动每次都发命令，画布会被无意义的事件塞满，撤销栈也会被冲掉。
    func fitHeight(_ id: BlockID, _ height: CGFloat) {
        // 生成后的两趟量高：先只收集，收齐了由 AgentSession 一次 setFrames（§3.4）
        if let sink = measureSink {
            sink(id, height)
            return
        }
        guard let block = block(id), block.kind != .group else { return }
        guard editingBlock != id else { return }
        guard let canvas else { return }
        let target = max(Frame.minHeight, height.rounded())
        guard abs(target - block.frame.height) > 2 else { return }
        let frame = Frame(
            x: block.frame.x,
            y: block.frame.y,
            width: block.frame.width,
            height: min(target, canvas.size.height - block.frame.y)
        )
        guard frame.height >= Frame.minHeight else { return }
        // 贴到画布底边时高度会被夹住：此时内容仍然更高，每次量高都算得出同一个 frame。
        // 不加这道相等判断就会每帧发一条 setFrames，事件流被灌满、撤销栈被冲光。
        guard frame != block.frame else { return }
        apply(.setFrames([FrameUpdate(id: id, frame: frame)]))
    }

    // MARK: - 外观 / 顺序 / 复制（P1.7）

    /// 检查器只对"单选一个非分组块"开放外观编辑：多选时改谁的样式都得猜。
    var singleSelectedBlock: Block? {
        guard selection.count == 1, let block = selectedBlocks.first, block.kind != .group else { return nil }
        return block
    }

    func setStyle(_ style: BlockStyle) {
        guard let block = singleSelectedBlock, block.style != style else { return }
        apply(.setBlockStyle(block.id, style))
    }

    /// 对指定块改外观（块上的 ⋯ → 外观弹层用：不依赖当前选中态）
    func setStyle(_ style: BlockStyle, for id: BlockID) {
        guard block(id)?.style != style else { return }
        apply(.setBlockStyle(id, style))
    }

    func bringForward() { reorder(by: 1) }
    func sendBackward() { reorder(by: -1) }

    private func reorder(by step: Int) {
        guard let canvas, let block = singleSelectedBlock else { return }
        let ordered = store.blocks(in: canvas.id)
        guard let index = ordered.firstIndex(where: { $0.id == block.id }) else { return }
        let target = index + step
        guard ordered.indices.contains(target) else { return }
        let other = ordered[target]
        // 一次性换两块的 z：一条事件 = 一步撤销。z 相同时交换没有效果，故按"落位"赋值。
        apply(.setZ([
            ZUpdate(id: block.id, z: other.z),
            ZUpdate(id: other.id, z: block.z)
        ]))
    }

    /// ⌘C 复制正文（纯文本）。按画布顺序拼接，多选时块之间空一行。
    /// 块内编辑时把标准编辑命令让回第一响应者（NSTextView），否则跑画布自己的动作。
    /// 菜单快捷键**先于**第一响应者匹配，禁用的菜单项也不会把键落回去 —— 只能在这里显式转发，
    /// 不然编辑时 ⌘A/⌘C/⌘V 全是死的（实测：⌘A 不选中、⌘C 不写剪贴板）。
    /// 菜单里的编辑动作先交给第一响应者，再退回画布语义。
    ///
    /// ⚠️ 判据**不能**是 `editingBlock != nil`：那是"画布块正在编辑"，而设置窗里根本没有块 ——
    ///    原实现这么写，⌘V 在设置页被整条吞掉（boss:「这个 api key 的输入框都不支持复制，你想我手打吗」）。
    ///    块编辑器和字段编辑器都是 `NSTextView`（field editor 是窗口借用的那个）。
    /// ⚠️ 用 `NSApplication.shared` 而不是 `NSApp`：`NSApp` 是 `NSApplication!`，而菜单（Commands）
    ///    在场景装配阶段就会被求值，那时 `NSApp` 还没赋值 —— 强解包直接 `Fatal error`（启动即崩）。
    func routeEdit(_ selector: Selector, fallback: @escaping () -> Void) {
        // ⚠️ 只看"是 NSTextView"不够：主窗启动时库面板的搜索框会拿到第一响应者，
        //    它同样是个 NSTextView 字段编辑器 —— 块选中着按 ⌘C 会被转给那个空搜索框，
        //    画布拷贝静默丢（实测剪贴板为空）。判据按三条优先级：
        let keyWindow = NSApplication.shared.keyWindow
        if let responder = keyWindow?.firstResponder as? NSTextView, responder.responds(to: selector) {
            // ① 块正在编辑：⌘A/⌘C/⌘X/⌘V 全是文本语义，直接给它
            if editingBlock != nil {
                NSApplication.shared.sendAction(selector, to: responder, from: nil)
                return
            }
            // ② 设置窗里的字段：整窗没有画布，任何字段都该拿到
            // ③ 主窗里的字段（库搜索 / 画布内查找）：**有选中文本**才让路，否则把动作留给画布
            if responder.isFieldEditor {
                let inSettings = keyWindow?.identifier?.rawValue.contains("SwiftUI_Settings") ?? false
                if inSettings || responder.selectedRange().length > 0 {
                    NSApplication.shared.sendAction(selector, to: responder, from: nil)
                    return
                }
            }
        }
        fallback()
    }

    func copySelectionText() {
        let ordered = blocks.filter { selection.contains($0.id) }
        let text = ordered.map(\.text).filter { !$0.isEmpty }.joined(separator: "\n\n")
        guard !text.isEmpty else {
            flash("选中的块没有正文可复制")
            return
        }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        flash(ordered.count > 1 ? "已复制 \(ordered.count) 个块的正文" : "已复制正文")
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
        // 选中了关系线时，Delete 删的是那条关系（画布上最自然的直觉）
        if selectedRelation != nil {
            deleteSelectedRelation()
            return
        }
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
        guard let canvas, !agentRunning else { return }
        do {
            _ = try store.undo(canvas.id)
        } catch {
            errorMessage = "\(error)"
            return
        }
        finishHistoryStep()
    }

    func redo() {
        guard let canvas, !agentRunning else { return }
        do {
            _ = try store.redo(canvas.id)
        } catch {
            errorMessage = "\(error)"
            return
        }
        finishHistoryStep()
    }

    private func finishHistoryStep() {
        revision += 1
        editingBlock = nil
        selection = selection.filter { store.block($0) != nil }
        atBoundary = false
        syncPersistence()
    }

    var canUndo: Bool { !agentRunning && (selectedCanvas.map { store.canUndo($0) } ?? false) }
    var canRedo: Bool { !agentRunning && (selectedCanvas.map { store.canRedo($0) } ?? false) }

    // MARK: - 关系

    func relations() -> [Relation] {
        selectedCanvas.map { store.relations(in: $0) } ?? []
    }

    func block(_ id: BlockID) -> Block? { store.block(id) }

    func beginLink(from id: BlockID) {
        linkDrag = LinkDrag(from: id, point: nil)
        selectedRelation = nil
    }

    func updateLink(to point: CGPoint?) {
        guard var drag = linkDrag else { return }
        drag.point = point
        linkDrag = drag
    }

    /// 松手：命中另一个块才弹标签选择器（没命中就当取消，不报错）。
    func endLink(at canvasPoint: CGPoint?) {
        guard let drag = linkDrag else { return }
        defer { linkDrag = nil }
        guard let point = canvasPoint else { return }
        let hit = blocks.first { $0.id != drag.from && $0.frame.cgRect.contains(point) }
        guard let target = hit else { return }
        pendingLink = PendingLink(from: drag.from, to: target.id)
    }

    func cancelLink() {
        linkDrag = nil
        pendingLink = nil
    }

    func confirmLink(label: RelationLabel, bidirectional: Bool) {
        guard let pending = pendingLink else { return }
        pendingLink = nil
        apply(.addRelation(from: pending.from, to: pending.to, label: label, bidirectional: bidirectional))
    }

    func deleteSelectedRelation() {
        guard let id = selectedRelation else { return }
        apply(.deleteRelation(id))
        selectedRelation = nil
    }

    // MARK: - 标签

    func setTags(_ names: [String]) {
        guard let canvas else { return }
        apply(.setCanvasTags(canvas.id, names))
    }

    func addTag(_ name: String) {
        guard let canvas else { return }
        var names = store.tags(of: canvas.id).map(\.name)
        guard !names.contains(name) else { return }
        names.append(name)
        setTags(names)
    }

    func removeTag(_ name: String) {
        guard let canvas else { return }
        setTags(store.tags(of: canvas.id).map(\.name).filter { $0 != name })
    }

    /// P4 §7：标签重命名（全局生效，所有画布跟着变）
    func renameTag(_ id: TagID, to name: String) {
        apply(.renameTag(id, name))
    }

    /// P4 §7：标签合并（from 合并进 into；当前筛选若指着 from 跟着挪到 into）
    func mergeTag(_ from: TagID, into: TagID) {
        guard apply(.mergeTags(from: from, into: into)) != nil else { return }
        if libraryTag == from { libraryTag = into }
        if graphTag == from {
            graphTag = into
            if mode == .graph { refreshGraph(resetFit: true) }
        }
        if searchTag == from {
            if isAskInProgress { cancelAsk() }
            searchTag = into
            if mode == .search { refreshSearch(resetCursor: true) }
        }
    }

    // MARK: - 画布库

    func rename(_ id: CanvasID, to title: String) {
        apply(.renameCanvas(id, title))
    }

    func duplicate(_ id: CanvasID) {
        if let newID = apply(.duplicateCanvas(id)) {
            selectedCanvas = CanvasID(raw: newID)
            selection = []
            needsInitialFit = true
        }
    }

    func setArchived(_ id: CanvasID, _ archived: Bool) {
        apply(.archiveCanvas(id, archived))
        if archived, selectedCanvas == id { selectedCanvas = store.canvases().first?.id }
    }

    func deletePermanently(_ id: CanvasID) {
        apply(.deleteCanvas(id))
        if selectedCanvas == id {
            selectedCanvas = store.canvases().first?.id
            selection = []
        }
    }
}

struct LinkDrag: Equatable {
    let from: BlockID
    var point: CGPoint?
}

struct PendingLink {
    let from: BlockID
    let to: BlockID
}

/// P4 §3：一级面。不改三栏骨架，只换中栏内容。
enum WorkspaceMode: String, CaseIterable, Identifiable {
    case canvas
    case graph
    case search

    var id: String { rawValue }

    var label: String {
        switch self {
        case .canvas: return "画布"
        case .graph: return "图谱"
        case .search: return "搜索"
        }
    }

    var shortcutHint: String {
        switch self {
        case .canvas: return "⌃1"
        case .graph: return "⌃2"
        case .search: return "⌃3"
        }
    }
}

/// P5.1 §3.5：搜索面上的两个页签（各自保留输入；不落盘）
enum SearchTab: String, CaseIterable, Identifiable {
    case search
    case ask

    var id: String { rawValue }

    var label: String {
        switch self {
        case .search: return "搜索"
        case .ask: return "提问"
        }
    }
}

/// P5.1 §3.5：提问状态机
enum AskPhase: Equatable {
    case idle
    /// 「正在从 N 张画布里找相关段落…」（召回 + 相关性筛选）
    case retrieving
    /// 「正在整理回答…」
    case answering
    case done(RAGAnswer)
    case failed(String)
}
