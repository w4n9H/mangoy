import SwiftUI
import MangoYCore

@main
@MainActor
struct MangoYApp: App {
    /// 演示数据只在"库是空的"且显式开了 demo 时铺一次——落盘走的是和正式使用完全同一条路，
    /// 所以演示模式也能验崩溃恢复（配合 `MANGOY_HOME` 指到临时目录）。
    init() {
        ShortcutCatalog.verifyUniqueBindings()
    }

    @StateObject private var model: WorkspaceModel = {
        #if DEBUG
        PerfProbe.mark("init-start")
        #endif
        guard let store = try? CanvasStore.open(.standard) else {
            let fallback = WorkspaceModel(store: CanvasStore())
            fallback.errorMessage = "打不开 ~/.mangoy，本次改动不会保存"
            return fallback
        }
        #if DEBUG
        PerfProbe.mark("store-open-done")
        #endif
        // P3 §6.1：UI 起来之前把上次异常退出没收尾的轮次收口（撤回未定稿轮 + 合成 finish）
        AgentRecovery.recover(store: store, traceStore: AgentTraceStore())
        DebugSeed.seedIfNeeded(store)
        DebugSeed.seedGraphDemoIfNeeded(store)
        DebugSeed.seedPerfLibIfNeeded(store)
        #if DEBUG
        PerfProbe.mark("seed-done")
        #endif
        let created = WorkspaceModel(store: store)
        #if DEBUG
        PerfProbe.mark("model-ready")
        #endif
        return created
    }()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(model)
                .frame(minWidth: 1100, minHeight: 720)
        }
        .defaultSize(width: 1285, height: 781)
        .windowResizability(.contentMinSize)
        // P4.2：紧凑工具栏 —— 模式切换放标题栏里时别把顶栏撑高、占画布空间
        .windowToolbarStyle(.unifiedCompact)
        // P2.1：设置页（⌘, 由系统挂在 App 菜单上）。左分类 + 右卡片，见 `SettingsView.swift`。
        Settings {
            SettingsView()
                .environmentObject(model)
        }
        .commands {
            CommandGroup(replacing: .undoRedo) {
                Button("撤销") { model.undo() }
                    .catalogShortcut(.undo)
                    .disabled(!model.canUndo || model.editingBlock != nil || model.agentRunning)
                Button("重做") { model.redo() }
                    .catalogShortcut(.redo)
                    .disabled(!model.canRedo || model.editingBlock != nil || model.agentRunning)
            }
            // ⌘N 被系统「New」占着（它会开新窗口，我们不支持多窗口），整组换掉
            CommandGroup(replacing: .newItem) {
                Button("新建画布") { model.newCanvas() }
                    .catalogShortcut(.newCanvas)
                Button("新建文本块") { model.addBlock(at: centerOfCanvas) }
                    .catalogShortcut(.newBlock)
                    .disabled(model.canvas == nil)
                Button("复制画布") {
                    if let canvas = model.canvas { model.duplicate(canvas.id) }
                }
                .catalogShortcut(.duplicateCanvas)
                .disabled(model.canvas == nil)
            }
            // 系统「全选」占着 ⌘A 且优先，只能整组替换掉 pasteboard 才能拿到这个键。
            // 代价：菜单栏这几个不再是系统项 —— 一律靠 `routeEdit` 转发给第一响应者
            // （块编辑器、输入条、搜索框、设置页的 key 输入框都是 NSTextView），没有文本焦点才走画布语义。
            // 主窗点非文本控件时由 `FieldFocusResetter` 收回字段编辑器焦点，避免旧字段吃掉画布 ⌘C。
            CommandGroup(replacing: .pasteboard) {
                // ⚠️ 这四项**一律不挂 `.disabled`**：`enabled` 跟着"第一响应者是不是文本控件"变的写法
                //    实测不刷新 —— 点进设置页的 key 输入框后，菜单项仍是 disabled，⌘V 直接被吞
                //    （2026-12-14：「这个 api key 的输入框都不支持复制，你想我手打吗」）。
                //    所以改成恒启用 + `routeEdit` 现场判：有文本焦点就转发，没有才走画布语义。
                //    代价：没有文本焦点时按 ⌘C 会弹一句「选中的块没有正文可复制」，不算问题。
                Button("全选块") { model.routeEdit(#selector(NSText.selectAll(_:))) { model.selectAll() } }
                    .catalogShortcut(.selectAll)
                Button("在画布内查找") { model.openFind() }
                    .catalogShortcut(.findInCanvas)
                    .disabled(model.canvas == nil)
                Button("拷贝正文") { model.routeEdit(#selector(NSText.copy(_:))) { model.copySelectionText() } }
                    .catalogShortcut(.copy)
                Button("剪切") { model.routeEdit(#selector(NSText.cut(_:))) {} }
                    .catalogShortcut(.cut)
                Button("粘贴") { model.routeEdit(#selector(NSText.paste(_:))) {} }
                    .catalogShortcut(.paste)
            }
            CommandMenu("画布") {
                // P4 §3：一级切换（画布 / 图谱 / 搜索）
                Button("画布") { model.setMode(.canvas) }
                    .catalogShortcut(.modeCanvas)
                Button("图谱") { model.setMode(.graph) }
                    .catalogShortcut(.modeGraph)
                Button("搜索") { model.setMode(.search) }
                    .catalogShortcut(.modeSearch)
                Button("搜索所有画布…") { model.openGlobalSearch() }
                    .catalogShortcut(.globalSearch)
                Divider()
                Button("适应内容") { model.fit() }
                    .catalogShortcut(.fit)
                Button("回到 100%") { model.zoomReset() }
                    .catalogShortcut(.zoom100)
                Divider()
                Button("分享画布图片") { model.shareCanvasImage() }
                    .catalogShortcut(.shareCanvas)
                    .disabled(model.canvas == nil)
                Button("导出画布图片…") { model.exportCanvasImage() }
                    .catalogShortcut(.exportCanvas)
                    .disabled(model.canvas == nil)
                Divider()
                Button(model.inspectorVisible ? "收起右栏" : "展开右栏") {
                    MangoTheme.Motion.run(.easeInOut(duration: 0.18)) { model.inspectorVisible.toggle() }
                }
                .catalogShortcut(.toggleInspector)
                Divider()
                Button("编组") { model.groupSelection() }
                    .catalogShortcut(.group)
                    .disabled(model.selection.count < 2)
                Button("解组") { model.ungroupSelection() }
                    .catalogShortcut(.ungroup)
                    .disabled(model.selection.isEmpty)
                Divider()
                Button("删除选中块") { model.deleteSelection() }
                    .catalogShortcut(.deleteSelection)
                    // 编辑时让位给 NSTextView 的退格（否则打字按删除键 = 删块）
                    .disabled(model.selection.isEmpty || model.editingBlock != nil)
            }
            CommandGroup(replacing: .help) {
                Button("快捷键一览") { model.showShortcutSheet = true }
                    .catalogShortcut(.shortcutsHelp)
            }
        }
    }

    private var centerOfCanvas: CGPoint {
        guard let canvas = model.canvas else { return .zero }
        return CGPoint(x: canvas.size.width / 2, y: canvas.size.height / 2)
    }
}

/// 仅开发期铺场：`MANGOY_DEMO=1` / 启动参数 `--demo` / 存在 /tmp/mangoy-demo 时，建一张带 4 个块的画布。
/// 三个口子是因为 `open` 传参不可靠（实测 --args 有时到不了 argv），留一个文件开关最稳。
/// 正常启动是空库——空态要先被真实用户看到，不能靠假数据撑场面。
enum DebugSeed {
    /// 三个入口都能触发演示铺场（`open app --args --demo` 传不进 argv，见 memory 记录）。
    static var isEnabled: Bool {
        ProcessInfo.processInfo.environment["MANGOY_DEMO"] == "1"
            || CommandLine.arguments.contains("--demo")
            || FileManager.default.fileExists(atPath: "/tmp/mangoy-demo")
    }

    @MainActor
    static func seedIfNeeded(_ store: CanvasStore) {
        guard isEnabled, store.canvases(includingArchived: true).isEmpty else { return }
        guard let created = try? store.apply(.createCanvas(title: "AI 时代的信息整理", size: Size(CanvasDefaults.size))),
              let raw = created.newID
        else { return }
        let canvas = CanvasID(raw: raw)

        let samples: [(BlockKind, Frame, String, String)] = [
            (.text, Frame(x: 160, y: 160, width: 460, height: 200), "问题", "信息很多，结构很少。链接、摘录和聊天记录彼此分散，难以形成完整理解。"),
            (.webSummary, Frame(x: 680, y: 160, width: 460, height: 200), "来源 · 网页", "网页与文档是起点：保留标题、正文和来源，不把原文与结论混在一起。"),
            (.text, Frame(x: 160, y: 480, width: 460, height: 200), "核心观点", "先形成结构，再决定保存什么。Agent 给初稿，人通过移动、连接与改写形成判断。"),
            (.docSummary, Frame(x: 680, y: 480, width: 460, height: 200), "原则", "每个结论都能回到来源；没有依据时明确说明，不补写看似合理的答案。"),
        ]
        for (kind, frame, title, text) in samples {
            _ = try? store.apply(.addBlock(canvas: canvas, kind: kind, frame: frame, title: title, text: text, source: nil))
        }
        let blocks = store.blocks(in: canvas)
        if blocks.count >= 4 {
            _ = try? store.apply(.addRelation(from: blocks[0].id, to: blocks[2].id, label: .supports, bidirectional: false))
            _ = try? store.apply(.addRelation(from: blocks[1].id, to: blocks[3].id, label: .cites, bidirectional: true))
            _ = try? store.apply(.setCanvasTags(canvas, ["知识管理", "方法论"]))
        }
    }

    /// P4.4 走查口子：`MANGOY_GRAPH_DEMO=1` 时造 20 张画布、8 个标签、若干显式关联，
    /// 用来手测图谱 20 节点可读性（只在空库上铺一次）
    @MainActor
    static func seedGraphDemoIfNeeded(_ store: CanvasStore) {
        guard ProcessInfo.processInfo.environment["MANGOY_GRAPH_DEMO"] == "1" else { return }
        guard store.canvases(includingArchived: true).isEmpty else { return }
        let tags = ["方法论", "知识管理", "设计", "研究", "产品", "写作", "阅读", "系统"]
        var ids: [CanvasID] = []
        for index in 0..<20 {
            guard let created = try? store.apply(
                .createCanvas(title: "画布 \(index + 1)", size: Size(CanvasDefaults.size))
            ), let raw = created.newID else { continue }
            let id = CanvasID(raw: raw)
            ids.append(id)
            let first = tags[index % tags.count]
            let second = tags[(index + 3) % tags.count]
            _ = try? store.apply(.setCanvasTags(id, [first, second]))
            if index < 12 {
                _ = try? store.apply(
                    .addBlock(
                        canvas: id,
                        kind: .text,
                        frame: Frame(x: 200, y: 200, width: 320, height: 120),
                        title: "要点",
                        text: "画布 \(index + 1) 的内容",
                        source: nil
                    )
                )
            }
        }
        let labels: [RelationLabel] = [.supports, .cites, .contrasts, .extends]
        for index in stride(from: 0, to: 15, by: 2) {
            guard index + 1 < ids.count else { break }
            _ = try? store.apply(
                .linkCanvases(
                    from: ids[index],
                    to: ids[index + 1],
                    label: labels[(index / 2) % labels.count],
                    bidirectional: index % 4 == 0
                )
            )
        }
        _ = try? store.apply(.linkCanvases(from: ids[0], to: ids[5], label: .supports, bidirectional: true))
        _ = try? store.apply(.linkCanvases(from: ids[3], to: ids[9], label: .cites, bidirectional: false))
    }

    /// P6.2 走查口子：`MANGOY_PERF_LIB=1` 时铺基准库（20 画布；首张 200 块 + 其余 19 张各 5 块，
    /// 外加标签与画布关联）。只在空库上铺一次，供拖拽帧率 / 搜索 / 图谱 / 启动基线测量。
    @MainActor
    static func seedPerfLibIfNeeded(_ store: CanvasStore) {
        guard ProcessInfo.processInfo.environment["MANGOY_PERF_LIB"] == "1" else { return }
        guard store.canvases(includingArchived: true).isEmpty else { return }
        let tags = ["方法论", "知识管理", "设计", "研究", "产品", "写作", "阅读", "系统"]
        let kinds: [BlockKind] = [.text, .webSummary, .docSummary, .text]
        var ids: [CanvasID] = []
        for index in 0..<20 {
            guard let created = try? store.apply(
                .createCanvas(title: "基准画布 \(index + 1)", size: Size(CanvasDefaults.size))
            ), let raw = created.newID else { continue }
            let id = CanvasID(raw: raw)
            ids.append(id)
            _ = try? store.apply(.setCanvasTags(id, [tags[index % tags.count], tags[(index + 3) % tags.count]]))
        }
        guard let first = ids.first else { return }

        // 其余 19 张各 5 块（搜索 / 图谱用；先铺，保证最后更新的首张打开即 200 块）
        let words = ["信息", "结构", "来源", "原则", "知识"]
        for (offset, canvas) in ids.dropFirst().enumerated() {
            for row in 0..<5 {
                _ = try? store.apply(
                    .addBlock(
                        canvas: canvas,
                        kind: .text,
                        frame: Frame(x: 120 + CGFloat(row) * 340, y: 140, width: 300, height: 90),
                        title: "要点 \(offset + 1)-\(row + 1)",
                        text: "基准库第 \(offset + 2) 张画布，主题是\(words[(offset + row) % words.count])与\(words[(offset + row + 2) % words.count])。",
                        source: nil
                    )
                )
            }
        }

        // 首张：200 块 10×20 栅格（210×60，间距 20/12），占满 2400×1600 画布
        var firstBlocks: [BlockID] = []
        for index in 0..<200 {
            let col = index % 10
            let row = index / 10
            let frame = Frame(
                x: 48 + CGFloat(col) * 230,
                y: 44 + CGFloat(row) * 74,
                width: 210,
                height: 60
            )
            if let block = try? store.apply(
                .addBlock(
                    canvas: first,
                    kind: kinds[index % kinds.count],
                    frame: frame,
                    title: "块 \(index + 1)",
                    text: "这是基准库第 \(index + 1) 条内容，用来量 200 块画布的平移、缩放与拖拽帧率。",
                    source: nil
                )
            ), let raw = block.newID {
                firstBlocks.append(BlockID(raw: raw))
            }
        }
        if firstBlocks.count >= 60 {
            for index in 0..<40 {
                let from = firstBlocks[index]
                let to = firstBlocks[min(firstBlocks.count - 1, index + 10)]
                _ = try? store.apply(.addRelation(from: from, to: to, label: .supports, bidirectional: false))
            }
        }

        // 画布关联：图谱 20 节点 + ~24 边
        let labels: [RelationLabel] = [.supports, .cites, .contrasts, .extends]
        for index in stride(from: 0, to: ids.count, by: 3) where index + 1 < ids.count {
            _ = try? store.apply(.linkCanvases(from: ids[index], to: ids[index + 1],
                                               label: labels[(index / 3) % labels.count],
                                               bidirectional: index % 6 == 0))
            _ = try? store.apply(.linkCanvases(from: ids[index], to: ids[(index + 5) % ids.count],
                                               label: .extends, bidirectional: false))
        }

        // 基准库默认打开首张（200 块）：rename 会刷新 updatedAt，让它排在画布列表最前
        _ = try? store.apply(.renameCanvas(first, "基准画布 1 · 200 块"))
    }
}
