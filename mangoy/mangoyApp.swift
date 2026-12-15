import SwiftUI
import MangoYCore

@main
@MainActor
struct MangoYApp: App {
    /// 演示数据只在"库是空的"且显式开了 demo 时铺一次——落盘走的是和正式使用完全同一条路，
    /// 所以演示模式也能验崩溃恢复（配合 `MANGOY_HOME` 指到临时目录）。
    @StateObject private var model: WorkspaceModel = {
        guard let store = try? CanvasStore.open(.standard) else {
            let fallback = WorkspaceModel(store: CanvasStore())
            fallback.errorMessage = "打不开 ~/.mangoy，本次改动不会保存"
            return fallback
        }
        // P3 §6.1：UI 起来之前把上次异常退出没收尾的轮次收口（撤回未定稿轮 + 合成 finish）
        AgentRecovery.recover(store: store, traceStore: AgentTraceStore())
        DebugSeed.seedIfNeeded(store)
        DebugSeed.seedGraphDemoIfNeeded(store)
        return WorkspaceModel(store: store)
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
                    .keyboardShortcut("z", modifiers: .command)
                    .disabled(!model.canUndo || model.editingBlock != nil || model.agentRunning)
                Button("重做") { model.redo() }
                    .keyboardShortcut("z", modifiers: [.command, .shift])
                    .disabled(!model.canRedo || model.editingBlock != nil || model.agentRunning)
            }
            // ⌘N 被系统「New」占着（它会开新窗口，我们不支持多窗口），整组换掉
            CommandGroup(replacing: .newItem) {
                Button("新建画布") { model.newCanvas() }
                    .keyboardShortcut("n", modifiers: .command)
                Button("新建文本块") { model.addBlock(at: centerOfCanvas) }
                    .keyboardShortcut("t", modifiers: [.command, .shift])
                    .disabled(model.canvas == nil)
                Button("复制画布") {
                    if let canvas = model.canvas { model.duplicate(canvas.id) }
                }
                .keyboardShortcut("d", modifiers: .command)
                .disabled(model.canvas == nil)
            }
            // 系统「全选」占着 ⌘A 且优先，只能整组替换掉 pasteboard 才能拿到这个键。
            // 代价：菜单栏这几个不再是系统项 —— 一律靠 `routeEdit` 转发给第一响应者
            // （块编辑器、设置页的 key 输入框都是 NSTextView），没有文本焦点才走画布语义。
            CommandGroup(replacing: .pasteboard) {
                // ⚠️ 这四项**一律不挂 `.disabled`**：`enabled` 跟着"第一响应者是不是文本控件"变的写法
                //    实测不刷新 —— 点进设置页的 key 输入框后，菜单项仍是 disabled，⌘V 直接被吞
                //    （2026-12-14：「这个 api key 的输入框都不支持复制，你想我手打吗」）。
                //    所以改成恒启用 + `routeEdit` 现场判：有文本焦点就转发，没有才走画布语义。
                //    代价：没有文本焦点时按 ⌘C 会弹一句「选中的块没有正文可复制」，不算问题。
                Button("全选块") { model.routeEdit(#selector(NSText.selectAll(_:))) { model.selectAll() } }
                    .keyboardShortcut("a", modifiers: .command)
                Button("在画布内查找") { model.openFind() }
                    .keyboardShortcut("f", modifiers: .command)
                    .disabled(model.canvas == nil)
                Button("拷贝正文") { model.routeEdit(#selector(NSText.copy(_:))) { model.copySelectionText() } }
                    .keyboardShortcut("c", modifiers: .command)
                Button("剪切") { model.routeEdit(#selector(NSText.cut(_:))) {} }
                    .keyboardShortcut("x", modifiers: .command)
                Button("粘贴") { model.routeEdit(#selector(NSText.paste(_:))) {} }
                    .keyboardShortcut("v", modifiers: .command)
            }
            CommandMenu("画布") {
                // P4 §3：一级切换（画布 / 图谱 / 搜索）
                Button("画布") { model.setMode(.canvas) }
                    .keyboardShortcut("1", modifiers: .control)
                Button("图谱") { model.setMode(.graph) }
                    .keyboardShortcut("2", modifiers: .control)
                Button("搜索") { model.setMode(.search) }
                    .keyboardShortcut("3", modifiers: .control)
                Button("搜索所有画布…") { model.openGlobalSearch() }
                    .keyboardShortcut("f", modifiers: [.command, .shift])
                Divider()
                Button("适应内容") { model.fit() }
                    .keyboardShortcut("0", modifiers: .command)
                Button("回到 100%") { model.zoomReset() }
                    .keyboardShortcut("1", modifiers: .command)
                Divider()
                Button(model.inspectorVisible ? "收起右栏" : "展开右栏") {
                    MangoTheme.Motion.run(.easeInOut(duration: 0.18)) { model.inspectorVisible.toggle() }
                }
                .keyboardShortcut("i", modifiers: [.command, .option])
                Divider()
                Button("编组") { model.groupSelection() }
                    .keyboardShortcut("g", modifiers: .command)
                    .disabled(model.selection.count < 2)
                Button("解组") { model.ungroupSelection() }
                    .keyboardShortcut("g", modifiers: [.command, .shift])
                    .disabled(model.selection.isEmpty)
                Divider()
                Button("删除选中块") { model.deleteSelection() }
                    .keyboardShortcut(.delete, modifiers: [])
                    // 编辑时让位给 NSTextView 的退格（否则打字按删除键 = 删块）
                    .disabled(model.selection.isEmpty || model.editingBlock != nil)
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
}
