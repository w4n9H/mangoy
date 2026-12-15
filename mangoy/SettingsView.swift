import AppKit
import SwiftUI
import MangoYCore

/// 设置窗的**外壳**：左列分类（`List` 的 sidebar 样式）+ 右栏卡片流。
///
/// 版式照 MangoX `Views/Settings/SettingsCategory.swift`（`SettingsShell`）与
/// `SettingsView.settingsCard()`：卡片 `padding 16 / 圆角 10 / 1px 描边`，
/// 行 = 左「13 semibold 标题 + 3pt + 11 muted 说明」、右控件，段间 `Divider`。
///
/// ⚠️ 上一版把「只有一把 key」当成「不需要分类栏」，那是看错了范围 —— 外观、新建画布尺寸、
///    库位置与规模、版本都是可配/可查的，一列竖着堆下去就是 MangoX 之前那个「排版太混乱」。
///
/// 分类的判据是 MangoX 那条：**按用户要干什么分，不按代码里 section 的先后**。
/// 只放**今天真能改或真能查**的项 —— 没有消费方的开关（如默认模型/思考强度，P2.5 才有输入条）
/// 宁可先不出现，也不摆一个拨了没反应的控件。
struct SettingsView: View {
    /// 非可选：`List` 的可选 selection 会在「再点一次当前行」时被置 nil（空态），
    /// 而设置窗永远得有一页 —— 所以在这里把 nil 吃掉，不让它透传。
    @State private var category: SettingsCategory = SettingsCategory.initial
    @State private var hoveredCategory: SettingsCategory?

    var body: some View {
        HStack(spacing: 0) {
            // 左列用与工作台左栏同款的自绘行（`selected` 柔底 + 3pt accent 竖条），
            // 不吃 List 的系统实心高亮 —— 浅 / 深色下和主窗口保持同一套选中语言。
            ScrollView {
                VStack(spacing: 2) {
                    ForEach(SettingsCategory.allCases) { item in
                        let active = category == item
                        Button {
                            category = item
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: item.icon)
                                    .font(MangoType.ui)
                                    .frame(width: 18)
                                Text(item.title)
                                    .font(active ? MangoType.ui : MangoType.body)
                                Spacer(minLength: 0)
                            }
                            .foregroundStyle(active ? MangoTheme.accentAction : MangoTheme.textSecondary)
                            .padding(.horizontal, 10)
                            .frame(height: 34)
                            .background(RoundedRectangle(cornerRadius: MangoTheme.Radius.md)
                                .fill(active ? MangoTheme.selected
                                      : (hoveredCategory == item ? MangoTheme.hover : Color.clear)))
                            .overlay(alignment: .leading) {
                                if active {
                                    RoundedRectangle(cornerRadius: 1.5)
                                        .fill(MangoTheme.accent)
                                        .frame(width: 3, height: 16)
                                }
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .onHover { hovering in
                            hoveredCategory = hovering ? item : nil
                        }
                    }
                }
                .padding(.horizontal, 8)
                .padding(.top, 12)
            }
            .frame(width: MangoTheme.Metric.settingsSidebarWidth)
            .background(MangoTheme.bgSidebar)

            Rectangle()
                .fill(MangoTheme.divider)
                .frame(width: MangoTheme.Metric.hairline)
                .frame(maxHeight: .infinity)

            ScrollView {
                VStack(alignment: .leading, spacing: MangoTheme.Metric.settingsCardSpacing) {
                    switch category {
                    case .general: GeneralSettingsPage()
                    case .model: AgentSettingsPage()
                    case .rag: RAGSettingsPage()
                    case .data: DataSettingsPage()
                    case .service: ServiceSettingsPage()
                    case .about: AboutSettingsPage()
                    }
                }
                .padding(MangoTheme.Metric.settingsPadding)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .background(MangoTheme.bgBase)
        }
        .frame(width: MangoTheme.Metric.settingsWindowWidth,
               height: MangoTheme.Metric.settingsWindowHeight)
        .tint(MangoTheme.accent)
        .onAppear {
            // SwiftUI `Settings` 场景的窗题是「<App 名> Settings」，本 App 没有本地化表 ⇒
            // 中文界面里只剩一个英文词。判据用 SwiftUI 自己的窗口 identifier（实测
            // `com_apple_SwiftUI_Settings_window`），拿不到就不动 —— **不按标题猜**，猜错会改到主窗口。
            DispatchQueue.main.async {
                for window in NSApp.windows where window.identifier?.rawValue.contains("Settings") == true {
                    window.title = "设置"
                    // P6.1a：窗从旧的 800×400 变大后仍沿用上次的右下角原点，会偏出屏幕中线；
                    // 每次打开都按目标尺寸摆到主屏可见区正中（设计稿 900×680，最小 780×520）。
                    window.contentMinSize = NSSize(width: 780, height: 520)
                    let content = NSRect(x: 0, y: 0,
                                         width: MangoTheme.Metric.settingsWindowWidth,
                                         height: MangoTheme.Metric.settingsWindowHeight)
                    let size = window.frameRect(forContentRect: content).size
                    if let screen = window.screen ?? NSScreen.main {
                        let vf = screen.visibleFrame
                        let origin = NSPoint(x: vf.midX - size.width / 2,
                                             y: vf.midY - size.height / 2)
                        window.setFrame(NSRect(origin: origin, size: size), display: true)
                    }
                }
            }
        }
    }
}

// MARK: - 分类

enum SettingsCategory: String, CaseIterable, Identifiable, Hashable {
    case general, model, rag, data, service, about

    var id: String { rawValue }

    /// DEBUG 走查口子：`MANGOY_SETTINGS_CATEGORY=rag` 启动即停在该分类页（仅截图/手测用）
    static var initial: SettingsCategory {
        #if DEBUG
        if let raw = ProcessInfo.processInfo.environment["MANGOY_SETTINGS_CATEGORY"],
           let picked = SettingsCategory(rawValue: raw) {
            return picked
        }
        #endif
        return .general
    }

    /// 用**线条字形**不用 `.fill`：这一列是导航，实心图标会在选中行里和胶囊底抢注意力。
    var icon: String {
        switch self {
        case .general: "slider.horizontal.3"
        case .model: "cpu"
        case .rag: "text.magnifyingglass"
        case .data: "externaldrive"
        case .service: "lock.shield"
        case .about: "info.circle"
        }
    }

    var title: String {
        switch self {
        case .general: "通用"
        case .model: "模型"
        case .rag: "库内问答"
        case .data: "数据"
        case .service: "开放服务"
        case .about: "关于"
        }
    }
}

// MARK: - 通用

/// 外观 + 新建画布尺寸。两项都**立刻生效**，不留「重启后生效」。
private struct GeneralSettingsPage: View {
    @AppStorage(AppAppearance.defaultsKey) private var appearanceRaw = AppAppearance.system.rawValue
    @AppStorage(CanvasSizePreset.defaultsKey) private var sizeRaw = CanvasSizePreset.standard.rawValue
    @AppStorage(CanvasViewOptions.autoFitKey) private var autoFit = true

    var body: some View {
        VStack(alignment: .leading, spacing: MangoTheme.Metric.settingsCardSpacing) {
            // 一张卡只放一行时**不要**再写卡片头 —— 那会变成「外观 / 外观」两行同一个词。
            // MangoX 的外观卡就是这么写的：行标题即卡片标题，说明挂在行上。
            settingsRow(title: "外观",
                        detail: "跟随系统 = 由 macOS 的浅色/深色设置决定。切换立即生效，影响全 App（含本窗）；浅色/深色是 App 级的，不改系统设置。") {
                Picker("", selection: $appearanceRaw) {
                    ForEach(AppAppearance.allCases) { mode in
                        Text(mode.label).tag(mode.rawValue)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
            }
            .settingsCard()

            settingsRow(title: "新建画布尺寸",
                        detail: "只影响之后新建的画布；已有画布保留自己的尺寸（1024×768 ~ 4096×3072）。三档都是 3:2，内容多的时候用大档，别靠缩放硬塞。") {
                Picker("", selection: $sizeRaw) {
                    ForEach(CanvasSizePreset.allCases) { preset in
                        Text(preset.label).tag(preset.rawValue)
                    }
                }
                .pickerStyle(.menu)
                .labelsHidden()
                .fixedSize()
            }
            .settingsCard()

            settingsRow(title: "打开画布时适应内容",
                        detail: "开 = 按块的包围盒缩放到刚好装下（空画布 100%）；关 = 一律 100% 打开，缩放自己来。") {
                Toggle("", isOn: $autoFit)
                    .toggleStyle(.switch)
                    .labelsHidden()
                    .fixedSize()
            }
            .settingsCard()
        }
        // 只在真的改了才动 `NSApp.appearance` —— 打开设置页就重设一遍会把
        // DEBUG 走查用的 `MANGOY_DEBUG_DARK` 覆盖掉。
        .onChange(of: appearanceRaw) { _, new in
            NSApp.appearance = AppAppearance(rawValue: new)?.appearance
        }
    }
}

/// App 级外观。三档与 MangoX 同款，但**走 `NSApp.appearance`**：
/// `.preferredColorScheme` 只作用于挂了它的那棵视图树，管不到 AppKit 的菜单/弹窗。
enum AppAppearance: String, CaseIterable, Identifiable {
    case system, light, dark

    static let defaultsKey = "ui.appearance"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .system: "跟随系统"
        case .light: "浅色"
        case .dark: "深色"
        }
    }

    var appearance: NSAppearance? {
        switch self {
        case .system: nil
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        }
    }

    static var current: AppAppearance {
        AppAppearance(rawValue: UserDefaults.standard.string(forKey: defaultsKey) ?? "") ?? .system
    }

    /// 启动时套一次。放在主窗口 `onAppear` —— App init 阶段 `NSApp` 还不保证能改外观。
    @MainActor static func applyCurrent() {
        NSApp.appearance = current.appearance
    }
}

/// 画布视图层面的开关（不是造型偏好，是"打开时要不要自动缩"）。
enum CanvasViewOptions {
    static let autoFitKey = "canvas.autoFitOnOpen"

    static var autoFitOnOpen: Bool {
        UserDefaults.standard.object(forKey: autoFitKey) as? Bool ?? true
    }
}

/// 新建画布的尺寸档。取值必须落在 `CanvasDefaults.minSize…maxSize` 之间（store 会校验）。
enum CanvasSizePreset: String, CaseIterable, Identifiable {
    case small = "1800x1200"
    case standard = "2400x1600"
    case large = "3600x2400"

    static let defaultsKey = "canvas.newSize"

    var id: String { rawValue }

    var size: CGSize {
        switch self {
        case .small: CGSize(width: 1800, height: 1200)
        case .standard: CGSize(width: 2400, height: 1600)
        case .large: CGSize(width: 3600, height: 2400)
        }
    }

    var label: String {
        "\(Int(size.width)) × \(Int(size.height))" + (self == .standard ? "（默认）" : "")
    }

    static var current: CanvasSizePreset {
        CanvasSizePreset(rawValue: UserDefaults.standard.string(forKey: defaultsKey) ?? "") ?? .standard
    }
}

// MARK: - 数据

/// 库位置 + 规模。**只读** —— 清理/迁移不该在设置页里一键做完。
private struct DataSettingsPage: View {
    @EnvironmentObject private var model: WorkspaceModel
    @State private var stats: Stats?

    private struct Stats {
        var canvases: Int
        var archived: Int
        var blocks: Int
        var events: Int
    }

    @State private var summary: MetricsSummary?
    @State private var metricsEventCount = 0
    @State private var showClearMetricsConfirm = false
    @State private var copiedSummary = false

    private var root: URL { PersistenceConfig.standard.logRoot }

    var body: some View {
        VStack(alignment: .leading, spacing: MangoTheme.Metric.settingsCardSpacing) {
            VStack(alignment: .leading, spacing: MangoTheme.Spacing.space3) {
                SettingsCardHeader(title: "画布库",
                                   detail: "事件流是唯一真相（append-only）；SQLite 只是投影，删掉还能从事件流重建。")
                MangoDivider()
                settingsRow(title: "位置", detail: "画布、事件流与投影库都在这一个目录里。") {
                    HStack(spacing: 8) {
                        Text(root.path)
                            .font(MangoType.mono(12))
                            .foregroundStyle(MangoTheme.textSecondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .textSelection(.enabled)
                            .frame(width: 240, alignment: .trailing)
                            .help(root.path)
                        Button("在 Finder 中显示") {
                            NSWorkspace.shared.activateFileViewerSelecting([root])
                        }
                        .fixedSize()
                    }
                }
                MangoDivider()
                settingsRow(title: "规模", detail: "块数与事件条数是当前库里的实际数量（含归档画布）。") {
                    Text(statsText)
                        .font(MangoType.meta)
                        .foregroundStyle(MangoTheme.textSecondary)
                        .monospacedDigit()
                }
            }
            .settingsCard()

            usageCard

            VStack(alignment: .leading, spacing: MangoTheme.Spacing.space3) {
                SettingsCardHeader(title: "说明", detail: nil)
                VStack(alignment: .leading, spacing: MangoTheme.Spacing.space1) {
                    note("撤销/重做也是事件（`undo(target:)`），不做「把日志改回去」，所以事件条数只增不减。")
                    note("撤销深度 \(CanvasDefaults.undoDepth) 步；块上限 \(CanvasDefaults.blockLimit) 块/画布。")
                    note("测试或多套数据时可以设 `MANGOY_HOME` 指到临时目录，不必动这份库。")
                }
            }
            .settingsCard()
        }
        .task {
            refresh()
            await loadMetrics()
        }
    }

    /// P6.3 §5.3：使用情况（仅本机）卡片
    private var usageCard: some View {
        VStack(alignment: .leading, spacing: MangoTheme.Spacing.space3) {
            HStack(alignment: .firstTextBaseline) {
                SettingsCardHeader(title: "使用情况（仅本机）",
                                   detail: "近 7 天；没有样本时显示「暂无样本」，不用 0 造成误解。")
                Spacer()
                Button(copiedSummary ? "已复制" : "复制摘要") { copyMetricsSummary() }
                    .fixedSize()
                    .disabled(summary == nil)
                Button("清空统计") { showClearMetricsConfirm = true }
                    .fixedSize()
                    .tint(MangoTheme.danger)
                    .disabled(metricsEventCount == 0)
            }
            MangoDivider()
            if let summary {
                signalRow("输入成功转成画布", value: ratioText(summary.inputToCanvas),
                          detail: "成功生成画布次数 / 输入条提交次数；取消或失败计入分母")
                MangoDivider()
                signalRow("生成后 7 天内继续人工编辑", value: ratioText(summary.continuedEditing),
                          detail: "生成画布里，7 天内出现人工编辑的占比")
                MangoDivider()
                signalRow("多轮修改任务完成", value: ratioText(summary.multiTurnCompletion),
                          detail: "同一画布第 2 轮起的 Agent 修改中，最后一轮完成且 24h 内未被撤销的占比")
                MangoDivider()
                signalRow("检索后跳转到来源", value: ratioText(summary.searchToResult),
                          detail: "至少点开过一次结果 / 引用的搜索或提问会话占比")
                MangoDivider()
                signalRow("本周被重新打开的画布", value: weeklyText(summary.weeklyReopened),
                          detail: "本周（ISO 周）打开过的、创建早于本周的画布数")
            } else {
                Text("统计中…")
                    .font(MangoType.meta)
                    .foregroundStyle(MangoTheme.textSecondary)
            }
            MangoDivider()
            Text("只存本机 `~/.mangoy/metrics/events.jsonl`；不记录问题正文与口令，不联网。")
                .font(MangoType.meta)
                .foregroundStyle(MangoTheme.textTertiary)
                .textSelection(.enabled)
        }
        .settingsCard()
        .confirmationDialog("清空本地使用统计？", isPresented: $showClearMetricsConfirm) {
            Button("清空统计", role: .destructive) {
                Task { await clearMetrics() }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("只清空 ~/.mangoy/metrics/events.jsonl，不影响画布、标签与对话记录。")
        }
    }

    private func signalRow(_ title: String, value: String, detail: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline) {
                Text(title)
                    .font(MangoType.section)
                    .foregroundStyle(MangoTheme.textPrimary)
                Spacer(minLength: 12)
                Text(value)
                    .font(MangoType.mono(12))
                    .foregroundStyle(MangoTheme.textSecondary)
                    .monospacedDigit()
            }
            Text(detail)
                .font(MangoType.meta)
                .foregroundStyle(MangoTheme.textTertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func ratioText(_ ratio: MetricsSummary.Ratio) -> String {
        guard let value = ratio.value else { return "暂无样本" }
        return String(format: "%.0f%%（%d/%d）", value * 100, ratio.numerator, ratio.denominator)
    }

    private func weeklyText(_ count: Int) -> String {
        metricsEventCount == 0 ? "暂无样本" : "\(count) 张"
    }

    private func copyMetricsSummary() {
        guard let summary else { return }
        let text = [
            "MangoY 使用情况（仅本机，近 7 天）",
            "输入成功转成画布：\(ratioText(summary.inputToCanvas))",
            "生成后 7 天内继续人工编辑：\(ratioText(summary.continuedEditing))",
            "多轮修改任务完成：\(ratioText(summary.multiTurnCompletion))",
            "检索后跳转到来源：\(ratioText(summary.searchToResult))",
            "本周被重新打开的画布：\(weeklyText(summary.weeklyReopened))",
        ].joined(separator: "\n")
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        copiedSummary = true
        Task {
            try? await Task.sleep(for: .seconds(1.5))
            copiedSummary = false
        }
    }

    private func loadMetrics() async {
        let metrics = MetricsStore()
        let events = await metrics.all()
        metricsEventCount = events.count
        let traceStore = AgentTraceStore(root: PersistenceConfig.standard.logRoot)
        var humanEdits: [MetricHumanEdit] = []
        var undos: [MetricUndo] = []
        var agentTurns: [MetricAgentTurn] = []
        var createdAt: [String: Date] = [:]
        for canvas in model.store.canvases(includingArchived: true) {
            let raw = canvas.id.raw.uuidString
            createdAt[raw] = canvas.createdAt
            for event in model.store.events(of: canvas.id) {
                if event.origin == .human, isHumanEdit(event.op) {
                    humanEdits.append(MetricHumanEdit(canvasID: raw, at: event.ts))
                }
                if case .undo = event.op {
                    undos.append(MetricUndo(canvasID: raw, at: event.ts))
                }
            }
            for run in traceStore.runs(for: canvas.id) {
                agentTurns.append(MetricAgentTurn(canvasID: raw, at: run.startedAt,
                                                  done: run.outcome == .done))
            }
        }
        summary = MetricsCalculator.summary(events: events,
                                            humanEdits: humanEdits,
                                            agentTurns: agentTurns,
                                            undos: undos,
                                            canvasCreatedAt: createdAt)
    }

    private func clearMetrics() async {
        await MetricsStore().clear()
        await loadMetrics()
    }

    private func isHumanEdit(_ op: EventOp) -> Bool {
        switch op {
        case .blockAdd, .blockTitle, .blockText, .blockStyle, .blockFrames, .blockZ,
             .blockDelete, .blockGroup, .relationAdd, .relationDelete:
            return true
        default:
            return false
        }
    }

    private var statsText: String {
        guard let stats else { return "统计中…" }
        return "\(stats.canvases) 张画布（归档 \(stats.archived)）· \(stats.blocks) 块 · \(stats.events) 条事件"
    }

    private func refresh() {
        let all = model.store.canvases(includingArchived: true)
        var blocks = 0
        var events = 0
        for canvas in all {
            blocks += model.store.blocks(in: canvas.id).count
            events += model.store.events(of: canvas.id).count
        }
        stats = Stats(canvases: all.count,
                      archived: all.filter(\.archived).count,
                      blocks: blocks,
                      events: events)
    }

    private func note(_ text: LocalizedStringKey) -> some View {
        Text(text)
            .font(MangoType.meta)
            .foregroundStyle(MangoTheme.textSecondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

// MARK: - 关于

private struct AboutSettingsPage: View {
    private var version: String {
        let short = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
        return "\(short)（build \(build)）"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: MangoTheme.Metric.settingsCardSpacing) {
            VStack(alignment: .leading, spacing: MangoTheme.Spacing.space3) {
                SettingsCardHeader(title: "MangoY", detail: "有限画布上的知识现场：一句话 → 一张可编辑的图。")
                MangoDivider()
                settingsRow(title: "版本", detail: "本机安装的这一份。") {
                    Text(version)
                        .font(MangoType.meta)
                        .foregroundStyle(MangoTheme.textSecondary)
                        .monospacedDigit()
                        .textSelection(.enabled)
                }
                MangoDivider()
                settingsRow(title: "仓库", detail: "源码与变更记录。") {
                    Button("github.com/w4n9H/mangoy") {
                        if let url = URL(string: "https://github.com/w4n9H/mangoy") {
                            NSWorkspace.shared.open(url)
                        }
                    }
                    .fixedSize()
                }
            }
            .settingsCard()

            VStack(alignment: .leading, spacing: MangoTheme.Spacing.space3) {
                SettingsCardHeader(title: "说明", detail: nil)
                Text("数据全部在本机：`~/.mangoy` 一个目录，不联网同步、不采集使用数据。只有你主动用 Agent 时，查询文本与网页地址才会发给 api.deepseek.com。")
                    .font(MangoType.meta)
                    .foregroundStyle(MangoTheme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .settingsCard()
        }
    }
}
