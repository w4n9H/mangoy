import AppKit
import SwiftUI
import MangoYCore

#if DEBUG
/// 走查指令只跑一次：进程内记账，`.task` 重跑也不会把同一条指令送进两轮
enum Walkthrough {
    private static var ran: Set<String> = []
    static func claim(_ raw: String) -> Bool {
        if ran.contains(raw) { return true }
        ran.insert(raw)
        return false
    }
}
#endif

struct RootView: View {
    @EnvironmentObject private var model: WorkspaceModel
    @Environment(\.openSettings) private var openSettings
    /// Agent 会话挂在根上：输入条（画布底部）与右栏步骤条看的是同一份状态
    @StateObject private var session = AgentSession(secrets: AgentSession.secretsForLaunch())

    var body: some View {
        HStack(spacing: 0) {
            LibraryPane()
                .frame(width: 244)
            Rectangle()
                .fill(MangoTheme.divider)
                .frame(width: MangoTheme.Metric.hairline)
            ZStack {
                switch model.mode {
                case .canvas:
                    CanvasPane()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                case .search:
                    SearchPane()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                case .graph:
                    GraphPane()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            // 图谱 / 搜索是只读面：右栏 Agent 让宽度，切回画布恢复原来的显隐
            if model.mode == .canvas, model.inspectorVisible {
                Rectangle()
                    .fill(MangoTheme.divider)
                    .frame(width: MangoTheme.Metric.hairline)
                InspectorPane()
                    .frame(width: 304)
                    .transition(.move(edge: .trailing).combined(with: .opacity))
            }
        }
        .frame(minWidth: 1100, minHeight: 720)
        .background(FieldFocusResetter().allowsHitTesting(false))
        .environmentObject(session)
        // P4 §3：一级切换（画布 / 图谱 / 搜索）放窗口工具栏正中：
        // 不占画布高度，也不浮在内容上压搜索框（悬浮胶囊试过，会压住搜索框/长标题）
        .toolbar {
            ToolbarItem(placement: .principal) {
                modeSwitch
            }
            ToolbarItem(placement: .primaryAction) {
                if model.mode == .canvas {
                    inspectorToggle
                }
            }
        }
        #if DEBUG
        // 走查用：系统外观不能靠 osascript 切（没有自动化授权），用环境变量强制一次
        .preferredColorScheme(
            ProcessInfo.processInfo.environment["MANGOY_DEBUG_DARK"] == "1" ? .dark : nil
        )
        #endif
        .onAppear {
            // 设置里选的外观（`ui.appearance`）在启动时套一次；改的时候由设置页自己 apply。
            AppAppearance.applyCurrent()
            session.loadHistory(for: model.selectedCanvas)
            #if DEBUG
            // 从终端直接跑二进制时不会自动到前台（LaunchServices 不知道这个实例），走查截图全靠它
            NSApp.activate(ignoringOtherApps: true)
            PerfProbe.mark("first-canvas-ready", "blocks=\(model.blocks.count)")
            #endif
        }
        .onChange(of: model.selectedCanvas) { _, canvas in
            session.loadHistory(for: canvas)
        }
        // P4 §6：画布改了（含撤销/重做）→ 搜索面结果跟着刷新（游标不跳回顶部）
        .onChange(of: model.revision) { _, _ in
            model.didChangeRevision()
        }
        .sheet(isPresented: $model.showShortcutSheet) {
            ShortcutCheatSheet()
        }
        .task {
            #if DEBUG
            // P6.2 性能走查口子：
            if let mode = ProcessInfo.processInfo.environment["MANGOY_PERF_MODE"] {
                await runPerfMode(mode)
            }
            if ProcessInfo.processInfo.environment["MANGOY_PERF_SEARCH"] == "1" {
                await runPerfSearch()
            }
            // P6.1e 走查口子：`MANGOY_WINDOW_SIZE=1100x720` 把主窗设成指定内容尺寸（验最小窗不裁切）
            if let raw = ProcessInfo.processInfo.environment["MANGOY_WINDOW_SIZE"] {
                let parts = raw.lowercased().split(separator: "x").compactMap { Double($0) }
                if parts.count == 2 {
                    try? await Task.sleep(for: .milliseconds(300))
                    if let w = NSApp.windows.first(where: {
                        $0.isVisible && $0.frame.height > 300
                            && !($0.identifier?.rawValue.contains("Settings") ?? false)
                    }) {
                        w.setContentSize(NSSize(width: parts[0], height: parts[1]))
                    }
                }
            }
            // P6.3 走查口子：启动即打开快捷键一览
            if ProcessInfo.processInfo.environment["MANGOY_SHORTCUT_SHEET"] == "1" {
                if !Walkthrough.claim("shortcut-sheet") {
                    try? await Task.sleep(for: .milliseconds(500))
                    model.showShortcutSheet = true
                }
            }
            // P4.4 走查口子：`MANGOY_MODE=graph` 启动即进图谱面（`MANGOY_GRAPH_SELECT=1` 再选中第一个节点）
            if let raw = ProcessInfo.processInfo.environment["MANGOY_MODE"],
               let next = WorkspaceMode(rawValue: raw) {
                let seen = Walkthrough.claim("mode:" + raw)
                if !seen {
                    try? await Task.sleep(for: .milliseconds(500))
                    model.setMode(next)
                    if next == .graph, ProcessInfo.processInfo.environment["MANGOY_GRAPH_SELECT"] == "1" {
                        try? await Task.sleep(for: .milliseconds(300))
                        if let first = model.graphSnapshot.nodes.first {
                            model.selectGraphNode(first.canvas)
                        }
                    }
                }
            }
            // P2.4 走查口子：`MANGOY_FAKE_DRAFT=1` 时用手写 draft 铺一张画布（不联网）
            if FakeDraft.isEnabled {
                try? await Task.sleep(for: .milliseconds(300))
                FakeDraft.installIfNeeded(model)
                // 同一进程里接着跑一句编辑指令（P2a 走查：假素材铺场 → 编辑 loop）
                if ProcessInfo.processInfo.environment["MANGOY_AGENT_INPUT"]?.isEmpty != false { return }
                try? await Task.sleep(for: .milliseconds(1800))   // 等两趟量高收尾
            }
            #if DEBUG
            // 走查口子：`MANGOY_SHARE_SNAPSHOT=<dir>` 把当前画布出两张 PNG（干净 / 带底部署名），
            // 并走一次分享剪贴板 —— 验出图通道（2x / 暗色 / footer）不必手点 NSSavePanel。
            if let dir = ProcessInfo.processInfo.environment["MANGOY_SHARE_SNAPSHOT"], !dir.isEmpty {
                let seen = Walkthrough.claim("share:" + dir)
                if !seen {
                    try? await Task.sleep(for: .milliseconds(700))
                    let base = URL(fileURLWithPath: dir, isDirectory: true)
                    try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
                    let plain = CanvasShare.writePNG(
                        model, to: base.appendingPathComponent("plain.png"), includeFooter: false)
                    let foot = CanvasShare.writePNG(
                        model, to: base.appendingPathComponent("footer.png"), includeFooter: true)
                    let shared = model.shareCanvasImage()
                    AgentSession.debugLog("share snapshot plain=\(plain) footer=\(foot) shared=\(shared)")
                }
            }
            #endif
            // P2.5 走查口子：`MANGOY_AGENT_INPUT="…"` 时等同于把它粘进输入条并回车。
            // 本机合成长按键盘事件进不了字段（P2.1 实测），手工验收只能走这条。
            if let raw = ProcessInfo.processInfo.environment["MANGOY_AGENT_INPUT"], !raw.isEmpty {
                try? await Task.sleep(for: .milliseconds(400))
                // `.task` 可能被重跑（视图身份变化），走查指令只应执行一次 —— 否则会真跑两轮
                let seen = Walkthrough.claim(raw)
                AgentSession.debugLog("walkthrough seen=\(seen)")
                guard !seen else { return }
                AgentSession.debugLog("walkthrough -> run")
                session.run(raw, model: model)
                // 走查口子：`MANGOY_AGENT_CANCEL_AFTER_MS=1500` 模拟"生成中点停止"
                if let ms = ProcessInfo.processInfo.environment["MANGOY_AGENT_CANCEL_AFTER_MS"].flatMap(Int.init) {
                    try? await Task.sleep(for: .milliseconds(ms))
                    session.cancel()
                }
            }
            // P4.2 走查口子：`MANGOY_SEARCH_QUERY="…"` 启动即进搜索面并填词；
            // `MANGOY_SEARCH_OPEN_FIRST=1` 再过 1 秒打开第一条（验"命中跳回块"）
            if let query = ProcessInfo.processInfo.environment["MANGOY_SEARCH_QUERY"], !query.isEmpty {
                let seen = Walkthrough.claim("search:" + query)
                guard !seen else { return }
                try? await Task.sleep(for: .milliseconds(600))
                model.setMode(.search)
                model.searchQuery = query
                if ProcessInfo.processInfo.environment["MANGOY_SEARCH_ARCHIVED"] == "1" {
                    model.setSearchIncludeArchived(true)
                }
                model.refreshSearch()
                if ProcessInfo.processInfo.environment["MANGOY_SEARCH_OPEN_FIRST"] == "1" {
                    try? await Task.sleep(for: .seconds(1))
                    model.openSearchHit()
                }
            }
            // P5.1b 走查口子：`MANGOY_ASK="问题"` 启动即进搜索面「提问」页签并提交；
            // `MANGOY_ASK_TAB_ONLY=1` 只切到提问页签不提交（验空态）
            if let question = ProcessInfo.processInfo.environment["MANGOY_ASK"], !question.isEmpty {
                let seen = Walkthrough.claim("ask:" + question)
                guard !seen else { return }
                try? await Task.sleep(for: .milliseconds(600))
                model.setMode(.search)
                model.searchTab = .ask
                if ProcessInfo.processInfo.environment["MANGOY_ASK_ARCHIVED"] == "1" {
                    model.setSearchIncludeArchived(true)
                }
                model.askQuestion = question
                if ProcessInfo.processInfo.environment["MANGOY_ASK_TAB_ONLY"] != "1" {
                    model.submitAsk()
                }
            }
            // P5.2b 走查口子：`MANGOY_SERVICE_AUTO_ON=1` 启动后自动开启本地服务（配合 curl 手测）；
            // `MANGOY_SERVICE_AUTO_OFF_MS=<ms>` 过一阵自动关闭（验关闭后连接被拒）
            if ProcessInfo.processInfo.environment["MANGOY_SERVICE_AUTO_ON"] == "1" {
                if !Walkthrough.claim("service-on") {
                    try? await Task.sleep(for: .milliseconds(900))
                    model.serviceController.turnOn()
                }
            }
            if let ms = ProcessInfo.processInfo.environment["MANGOY_SERVICE_AUTO_OFF_MS"].flatMap(Int.init) {
                if !Walkthrough.claim("service-off") {
                    try? await Task.sleep(for: .milliseconds(ms))
                    model.serviceController.turnOff()
                }
            }
            // P6.3 走查口子：`MANGOY_METRICS_DEMO=1` 往本机指标文件写一组演示事件（只在临时 MANGOY_HOME 下用）
            if ProcessInfo.processInfo.environment["MANGOY_METRICS_DEMO"] == "1",
               !Walkthrough.claim("metrics-demo") {
                let store = MetricsStore()
                let session = UUID()
                let canvasRaw = model.selectedCanvas?.raw.uuidString
                await store.record(MetricEvent(kind: .inputSubmitted, source: "agent"))
                await store.record(MetricEvent(kind: .inputSubmitted, source: "agent"))
                if let canvasRaw {
                    await store.record(MetricEvent(kind: .canvasGenerated, canvasID: canvasRaw, source: "agent"))
                    await store.record(MetricEvent(kind: .canvasCreated, canvasID: canvasRaw, source: "agent"))
                }
                await store.record(MetricEvent(kind: .searchSubmitted, sessionID: session, tab: "search", source: "search"))
                await store.record(MetricEvent(kind: .resultOpened, canvasID: canvasRaw, sessionID: session, tab: "search", source: "search"))
            }
            // P5.1b 走查口子：`MANGOY_SETTINGS_CATEGORY=rag` 启动后自动打开设置窗（配合上面的分类初值）
            if let category = ProcessInfo.processInfo.environment["MANGOY_SETTINGS_CATEGORY"], !category.isEmpty {
                let seen = Walkthrough.claim("settings:" + category)
                guard !seen else { return }
                try? await Task.sleep(for: .milliseconds(700))
                openSettings()
            }
            #endif
        }
        // P3 §6.3：落盘失败常驻黄条（不再闪 3 秒就消失）；下次写成功自动收掉
        .overlay(alignment: .top) {
            if let warning = model.persistenceWarning {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(MangoType.meta)
                    Text("改动还没写进磁盘：\(warning)")
                        .font(MangoType.meta)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                .foregroundStyle(MangoTheme.warning)
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(Capsule().fill(MangoTheme.warningSoft))
                .overlay(Capsule().strokeBorder(MangoTheme.warning.opacity(0.35), lineWidth: MangoTheme.Metric.hairline))
                .padding(.top, 10)
                .frame(maxWidth: 720)
                .allowsHitTesting(false)
            }
        }
        .overlay(alignment: .bottom) {
            Text(model.noticeMessage ?? " ")
                .font(MangoType.meta)
                .foregroundStyle(MangoTheme.textPrimary)
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(Capsule().fill(MangoTheme.surface))
                .overlay(Capsule().strokeBorder(MangoTheme.border, lineWidth: MangoTheme.Metric.hairline))
                .shadow(color: MangoTheme.shadowFloat,
                        radius: MangoTheme.shadowFloatRadius,
                        y: MangoTheme.shadowFloatY)
                .padding(.bottom, 16)
                .opacity(model.noticeMessage == nil ? 0 : 1)
                .animation(MangoTheme.Motion.fast, value: model.noticeMessage)
                .allowsHitTesting(false)
        }
        .alert(
            "注意",
            isPresented: Binding(
                get: { model.errorMessage != nil },
                set: { if !$0 { model.errorMessage = nil } }
            )
        ) {
            Button("知道了") { model.errorMessage = nil }
        } message: {
            Text(model.errorMessage ?? "")
        }
    }

    private var modeSwitch: some View {
        HStack(spacing: 2) {
            ForEach(WorkspaceMode.allCases) { item in
                let active = model.mode == item
                Button {
                    model.setMode(item)
                } label: {
                    Text(item.label)
                        .font(MangoType.ui)
                        .foregroundStyle(active ? MangoTheme.accentAction : MangoTheme.textSecondary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(
                            Capsule().fill(active ? MangoTheme.accentSoft : Color.clear)
                        )
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .help("\(item.label)（\(item.shortcutHint)）")
            }
        }
        .padding(2)
        .background(Capsule().fill(MangoTheme.inputWell))
        .overlay(Capsule().strokeBorder(MangoTheme.border, lineWidth: MangoTheme.Metric.hairline))
    }

    private var inspectorToggle: some View {
        Button {
            MangoTheme.Motion.run(MangoTheme.Motion.fast) { model.inspectorVisible.toggle() }
        } label: {
            Image(systemName: model.inspectorVisible ? "sidebar.right" : "sidebar.leading")
                .font(MangoType.ui)
                .foregroundStyle(MangoTheme.textSecondary)
                .frame(width: 28, height: 28)
                .contentShape(RoundedRectangle(cornerRadius: MangoTheme.Radius.md))
        }
        .buttonStyle(.plain)
        .help(model.inspectorVisible ? "收起右栏（⌥⌘I）" : "展开右栏（⌥⌘I）")
    }
    // MARK: - P6.2 性能走查（仅 DEBUG）

    #if DEBUG
    @MainActor
    private func runPerfMode(_ mode: String) async {
        if mode == "graphpan" {
            model.setMode(.graph)
        }
        if mode == "pan100" {
            model.zoom = 1
            model.centerContent()
        }
        try? await Task.sleep(for: .milliseconds(1200))
        let basePan = model.pan
        let baseZoom = model.zoom
        let baseGraphPan = model.graphPan
        // 先量 2 秒空闲出帧，确认显示链接本身正常
        PerfProbe.beginFrames()
        try? await Task.sleep(for: .seconds(2))
        PerfProbe.endFrames("canvas-\(mode)-idle", "blocks=\(model.blocks.count)")
        if mode == "zoom" {
            model.beginZoomPreview(anchor: CGPoint(x: model.viewport.width / 2, y: model.viewport.height / 2))
        }
        PerfProbe.beginDrive { t in
            guard t <= 5.0 else { return }
            switch mode {
            case "zoom":
                model.setZoomPreview(target: baseZoom * (1 + 0.35 * sin(t * 2)))
            case "graphpan":
                model.graphPan = CGSize(
                    width: baseGraphPan.width + 80 * sin(t * 2),
                    height: baseGraphPan.height + 50 * cos(t * 1.6)
                )
            default:
                model.pan = CGSize(
                    width: basePan.width + 160 * sin(t * 2),
                    height: basePan.height + 90 * cos(t * 1.6)
                )
            }
        }
        PerfProbe.mark("perf-drive-start", "mode=\(mode) blocks=\(model.blocks.count)")
        try? await Task.sleep(for: .seconds(5.5))
        PerfProbe.stopDrive()
        PerfProbe.endFrames("canvas-\(mode)", "blocks=\(model.blocks.count) graphNodes=\(model.graphSnapshot.nodes.count)")
        if mode == "zoom" {
            // 提交后要重新排一次 200 块 + 重栅格：单独量提交这一下的卡顿
            PerfProbe.beginFrames()
            PerfProbe.time("zoom-commit") { model.commitZoomPreview() }
            try? await Task.sleep(for: .milliseconds(900))
            PerfProbe.endFrames("zoom-commit-hold", "blocks=\(model.blocks.count)")
        }
        model.pan = basePan
        model.zoom = baseZoom
        model.graphPan = baseGraphPan
    }

    @MainActor
    private func runPerfSearch() async {
        try? await Task.sleep(for: .milliseconds(700))
        model.setMode(.search)
        try? await Task.sleep(for: .milliseconds(300))
        for word in ["信息", "信息结构", "来源", "原则", "知识"] {
            model.searchQuery = word
            model.refreshSearch(resetCursor: true)
            PerfProbe.mark("search-typed", "len=\(word.count) hits=\(model.searchHits.count)")
            try? await Task.sleep(for: .milliseconds(180))
        }
        PerfProbe.mark("search-typed-done")
    }
    #endif

}

/// 主窗点在非文本控件上时收回字段编辑器。`routeEdit` 按"第一响应者是不是 NSTextView"分流，
/// 不收回的话点过搜索框/输入条再点画布块，第一响应者还停在旧字段上，⌘C 被它吃掉（画布拷贝丢失）；
/// 而回到"有选中文本才让路"又会让输入条/搜索框在未选中时 ⌘C/⌘V/⌘A 全失效。
private struct FieldFocusResetter: NSViewRepresentable {
    func makeNSView(context: Context) -> FocusResetterView { FocusResetterView() }
    func updateNSView(_ nsView: FocusResetterView, context: Context) {}
}

private final class FocusResetterView: NSView {
    private var monitor: Any?

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
        guard window != nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown]) { [weak self] event in
            guard let window = self?.window, event.window === window else { return event }
            if let editor = window.firstResponder as? NSTextView, editor.isFieldEditor,
               !Self.hitsTextInput(event, in: window) {
                window.makeFirstResponder(nil)
            }
            return event
        }
    }

    deinit {
        if let monitor { NSEvent.removeMonitor(monitor) }
    }

    /// 字段编辑器本身是 NSTextView；未聚焦的字段命中 NSTextField（或 SwiftUI 的文本宿主视图）。
    private static func hitsTextInput(_ event: NSEvent, in window: NSWindow) -> Bool {
        guard let content = window.contentView else { return false }
        var view = (content.superview ?? content).hitTest(event.locationInWindow)
        while let current = view {
            if current is NSTextView || current is NSTextField { return true }
            view = current.superview
        }
        return false
    }
}
