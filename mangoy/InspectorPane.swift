import SwiftUI
import MangoYCore

/// 右栏：**窄化版的 Agent 对话区**（2026-12-15 boss 定）。
///
/// 一轮 = 用户那句（气泡）+ MangoY 的回应（可折叠的思考 / 工具调用 + 正文 output）。
/// 历史按画布落盘（`AgentTraceStore`），重开画布仍能回看每一轮。
/// 画布信息、选中、标签不在这儿；块外观收进块上的 ⋯ 菜单（`BlockAppearancePopover`）。
struct InspectorPane: View {
    @EnvironmentObject private var model: WorkspaceModel
    @EnvironmentObject private var session: AgentSession

    private var turns: [AgentTurn] { session.displayTurns }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            if turns.isEmpty {
                emptyState
            } else {
                turnList
                MangoDivider()
                footer
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(MangoTheme.bgSidebar)
    }

    private var header: some View {
        HStack(spacing: 6) {
            Text("对话")
                .font(MangoType.section)
                .foregroundStyle(MangoTheme.textPrimary)
            Spacer()
            Button {
                MangoTheme.Motion.run(MangoTheme.Motion.fast) { model.inspectorVisible.toggle() }
            } label: {
                Image(systemName: "sidebar.right")
                    .font(MangoType.ui)
                    .foregroundStyle(MangoTheme.textSecondary)
                    .frame(width: 28, height: 28)
                    .contentShape(RoundedRectangle(cornerRadius: MangoTheme.Radius.md))
            }
            .buttonStyle(.plain)
            .help("收起右栏（⌥⌘I）")
        }
        .frame(height: 40)
        .padding(.horizontal, 12)
    }

    private var emptyState: some View {
        EmptyStateView(
            symbol: "bubble.left.and.text.bubble.right",
            title: "还没有对话",
            detail: "生成或改这张画布时，你的那句话、它想了什么、调了什么工具、最后说了什么，会按轮留在这里。",
            compact: true
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .padding(.top, 12)
    }

    private var turnList: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 18) {
                    ForEach(turns) { turn in
                        TurnView(turn: turn)
                    }
                    Color.clear.frame(height: 1).id("bottom")
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 14)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .onChange(of: session.displayEntries) {
                withAnimation(MangoTheme.Motion.fast) {
                    proxy.scrollTo("bottom", anchor: .bottom)
                }
            }
        }
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("合计 \(String(format: "%.1f", session.elapsed))s · in \(session.usage.promptTokens) / out \(session.usage.completionTokens)")
                .font(MangoType.mono(10))
                .foregroundStyle(MangoTheme.textTertiary)
            Text("≈ ¥\(String(format: "%.3f", session.costYuan))" + (session.usage.cachedPromptTokens > 0 ? " · 缓存命中 \(session.usage.cachedPromptTokens)" : ""))
                .font(MangoType.mono(10))
                .foregroundStyle(MangoTheme.textMuted)
            // P3 §6.3：对话没存下来不只在 debug 日志里说
            if let error = session.traceWriteError {
                Text(error)
                    .font(MangoType.meta)
                    .foregroundStyle(MangoTheme.warning)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

// MARK: - 一轮对话

/// 用户那条在气泡里；Agent 那段：名字 + 折叠步骤 + 正文（Markdown 渲染）。
private struct TurnView: View {
    @EnvironmentObject private var model: WorkspaceModel
    @EnvironmentObject private var session: AgentSession
    let turn: AgentTurn

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let input = turn.input {
                VStack(alignment: .leading, spacing: 5) {
                    Text("你")
                        .font(MangoType.micro)
                        .foregroundStyle(MangoTheme.textTertiary)
                    Text(input.summary)
                        .font(MangoType.body)
                        .foregroundStyle(MangoTheme.textPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: MangoTheme.Radius.lg, style: .continuous)
                            .fill(MangoTheme.userBubble))
                }
            }

            if !turn.steps.isEmpty || !turn.outputs.isEmpty || turn.isRunning {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 5) {
                        Text("MangoY")
                            .font(MangoType.micro)
                            .foregroundStyle(MangoTheme.textTertiary)
                        if turn.isRunning {
                            ProgressView().controlSize(.mini)
                        }
                    }
                    if !turn.steps.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            ForEach(turn.steps) { TraceRow(entry: $0) }
                        }
                    }
                    ForEach(turn.outputs) { OutputView(entry: $0) }
                    if let label = turn.outcome?.label {
                        Text(label)
                            .font(MangoType.micro)
                            .foregroundStyle(badgeColor)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(badgeColor.opacity(0.12)))
                    }
                    undoFooter
                    retryFooter
                }
            }
        }
    }

    /// P3 §6.2：失败 / 取消 / 异常退出的轮次可以同句重发（新的一轮、新 cs，不复活旧轮）
    @ViewBuilder
    private var retryFooter: some View {
        if let input = turn.input?.summary, !input.isEmpty,
           let outcome = turn.outcome,
           outcome == .failed || outcome == .cancelled || outcome == .interrupted {
            Button("重发这一句") {
                session.run(input, model: model)
            }
            .buttonStyle(.borderless)
            .font(MangoType.meta)
            .foregroundStyle(MangoTheme.accentAction)
            .disabled(session.isRunning)
        }
    }

    /// P3 §5：本轮动了几次画布 / 能不能整组撤 / 是不是已经撤了 —— 全都读 store 的事实，不猜。
    @ViewBuilder
    private var undoFooter: some View {
        if let cs = turn.changeSetID, let canvas = model.selectedCanvas {
            HStack(spacing: 5) {
                if model.store.isUndone(cs, canvasID: canvas) {
                    Text("已撤销")
                    if model.store.topRedoChangeSet(canvas) == cs {
                        Text("· ⌘⇧Z 可恢复")
                    }
                } else if model.store.isUndoable(cs, canvasID: canvas) {
                    Text("\(turn.actionCount) 个动作")
                    Button("撤销本轮") {
                        _ = model.undo(changeSet: cs, canvas: canvas)
                    }
                    .buttonStyle(.borderless)
                    .foregroundStyle(MangoTheme.accentAction)
                    .disabled(session.isRunning || model.agentRunning)
                } else {
                    Text("\(turn.actionCount) 个动作")
                }
            }
            .font(MangoType.meta)
            .foregroundStyle(MangoTheme.textTertiary)
        }
    }

    private var badgeColor: Color {
        switch turn.outcome {
        case .failed, .interrupted: return MangoTheme.warning
        default: return MangoTheme.textSecondary
        }
    }
}

/// output 正文：正常走画布同一套 Markdown 渲染；失败的行保留橙色纯文本。
private struct OutputView: View {
    let entry: TraceEntry

    var body: some View {
        if entry.status == .failed {
            Text(entry.summary)
                .font(MangoType.uiRegular)
                .foregroundStyle(MangoTheme.warning)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            MarkdownBlocksView(blocks: MarkdownParser.parse(entry.summary),
                               style: BlockStyle(fontScale: .medium),
                               zoom: 1)
        }
    }
}

// MARK: - 单条步骤

/// 左边一条竖线标状态，右边一行「工具名 ……… 失败 392ms ›」；
/// 右栏太窄，收起时只留工具名、是否失败、耗时——搜了什么 / 抓了哪个 URL 收进展开后的详情里。
/// 成功的行不盖章（没标记就是成了），失败挂一个小「失败」标；可展开的点一下展开，默认收起。
private struct TraceRow: View {
    let entry: TraceEntry
    @State private var expanded = false

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            RoundedRectangle(cornerRadius: 1)
                .fill(barColor)
                .frame(width: 2)
            VStack(alignment: .leading, spacing: 4) {
                rowHeader
                if expanded { detailBox }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private var barColor: Color {
        switch entry.status {
        case .failed: return MangoTheme.warning
        case .running: return MangoTheme.accent
        case .ok: return MangoTheme.textMuted.opacity(0.4)
        }
    }

    private var rowHeader: some View {
        Button {
            guard entry.isExpandable else { return }
            withAnimation(MangoTheme.Motion.fast) { expanded.toggle() }
        } label: {
            HStack(spacing: 6) {
                if entry.status == .running {
                    ProgressView().controlSize(.mini)
                }
                Text(displayTitle)
                    .font(entry.kind == .tool ? MangoType.metaMedium : MangoType.meta)
                    .foregroundStyle(titleColor)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                if entry.status == .failed {
                    Text("失败")
                        .font(MangoType.micro)
                        .foregroundStyle(MangoTheme.warning)
                        .padding(.horizontal, 4)
                        .padding(.vertical, 1)
                        .background(Capsule().fill(MangoTheme.warningSoft))
                        .fixedSize()
                }
                Spacer(minLength: 4)
                if let duration = entry.durationText {
                    Text(duration)
                        .font(MangoType.meta.monospacedDigit())
                        .foregroundStyle(MangoTheme.textTertiary)
                        .layoutPriority(1)
                }
                if entry.isExpandable {
                    Image(systemName: "chevron.right")
                        .font(MangoType.micro)
                        .foregroundStyle(MangoTheme.textMuted)
                        .rotationEffect(.degrees(expanded ? 90 : 0))
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(helpText)
    }

    private var displayTitle: String {
        entry.kind == .tool ? TraceFormatter.displayName(entry.title) : entry.title
    }

    private var titleColor: AnyShapeStyle {
        entry.status == .failed ? AnyShapeStyle(MangoTheme.warning) : AnyShapeStyle(MangoTheme.textPrimary)
    }

    private var helpText: String {
        let hint: String
        if entry.kind == .thinking {
            hint = entry.isExpandable ? "点开看思考内容" : ""
        } else if entry.isExpandable {
            hint = "点开看结果"
        } else {
            hint = entry.summary
        }
        guard entry.kind == .tool, entry.title != displayTitle else { return hint }
        return hint.isEmpty ? entry.title : "\(entry.title) · \(hint)"
    }

    /// 展开后：参数摘要（搜了什么 / 哪个 URL）在上，结果或思考全文在下。
    private var detailBox: some View {
        VStack(alignment: .leading, spacing: 4) {
            if !entry.summary.isEmpty {
                Text(entry.summary)
                    .font(MangoType.meta)
                    .foregroundStyle(MangoTheme.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
            if !entry.detail.isEmpty {
                Text(entry.detail)
                    .font(MangoType.meta)
                    .foregroundStyle(MangoTheme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: MangoTheme.Radius.sm)
            .fill(MangoTheme.surfaceRaised))
    }
}
