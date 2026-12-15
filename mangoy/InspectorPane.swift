import SwiftUI
import MangoYCore

/// 右栏：**窄化版的 Agent 对话区**（2026-12-15 boss 定）。
///
/// 一轮 = 用户那句（气泡）+ MangoY 的回应（可折叠的思考 / 工具调用 + 正文 output）。
/// 历史按画布落盘（`AgentTraceStore`），重开画布仍能回看每一轮。
/// 画布信息、选中、标签不在这儿；块外观收进块上的 ⋯ 菜单（`BlockAppearancePopover`）。
struct InspectorPane: View {
    @EnvironmentObject private var session: AgentSession

    private var turns: [AgentTurn] { session.displayTurns }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if turns.isEmpty {
                emptyState
            } else {
                turnList
                Divider()
                footer
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(.ultraThinMaterial)
    }

    private var emptyState: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("还没有对话")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
            Text("生成或改这张画布时，你的那句话、它想了什么、调了什么工具、最后说了什么，会按轮留在这里。")
                .font(.system(size: 11))
                .foregroundStyle(.tertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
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
                withAnimation(.easeOut(duration: 0.15)) {
                    proxy.scrollTo("bottom", anchor: .bottom)
                }
            }
        }
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("合计 \(String(format: "%.1f", session.elapsed))s · in \(session.usage.promptTokens) / out \(session.usage.completionTokens)")
                .font(.system(size: 10).monospacedDigit())
                .foregroundStyle(.secondary)
            Text("≈ ¥\(String(format: "%.3f", session.costYuan))" + (session.usage.cachedPromptTokens > 0 ? " · 缓存命中 \(session.usage.cachedPromptTokens)" : ""))
                .font(.system(size: 10).monospacedDigit())
                .foregroundStyle(.tertiary)
            // P3 §6.3：对话没存下来不只在 debug 日志里说
            if let error = session.traceWriteError {
                Text(error)
                    .font(.system(size: 10))
                    .foregroundStyle(.orange)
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
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.secondary)
                    Text(input.summary)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.primary)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: 10).fill(Color.secondary.opacity(0.1)))
                }
            }

            if !turn.steps.isEmpty || !turn.outputs.isEmpty || turn.isRunning {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 5) {
                        Text("MangoY")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(.secondary)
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
                            .font(.system(size: 9.5, weight: .medium))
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
            .font(.system(size: 10))
            .foregroundStyle(Color.accentColor)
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
                    .foregroundStyle(Color.accentColor)
                    .disabled(session.isRunning || model.agentRunning)
                } else {
                    Text("\(turn.actionCount) 个动作")
                }
            }
            .font(.system(size: 10))
            .foregroundStyle(.tertiary)
        }
    }

    private var badgeColor: Color {
        switch turn.outcome {
        case .failed, .interrupted: return .orange
        default: return .secondary
        }
    }
}

/// output 正文：正常走画布同一套 Markdown 渲染；失败的行保留橙色纯文本。
private struct OutputView: View {
    let entry: TraceEntry

    var body: some View {
        if entry.status == .failed {
            Text(entry.summary)
                .font(.system(size: 11.5))
                .foregroundStyle(.orange)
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

/// 左边一条竖线，右边一行「› 名字 参数摘要 ……… 392ms」；
/// 可展开的（思考全文 / 工具结果）点一下展开，默认收起。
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
        case .failed: return .orange.opacity(0.55)
        case .running: return .accentColor.opacity(0.55)
        case .ok: return .secondary.opacity(0.22)
        }
    }

    private var rowHeader: some View {
        Button {
            guard entry.isExpandable else { return }
            withAnimation(.easeInOut(duration: 0.12)) { expanded.toggle() }
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Group {
                    if entry.status == .running {
                        ProgressView().controlSize(.mini)
                    } else if entry.isExpandable {
                        Image(systemName: expanded ? "chevron.down" : "chevron.right")
                            .font(.system(size: 8, weight: .semibold))
                    } else {
                        Color.clear.frame(width: 8, height: 8)
                    }
                }
                .frame(width: 10, alignment: .leading)

                Text(entry.title)
                    .font(.system(size: 11, weight: entry.kind == .tool ? .medium : .regular))
                    .foregroundStyle(titleColor)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                if !entry.summary.isEmpty {
                    Text(entry.summary)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                Spacer(minLength: 4)
                if let duration = entry.durationText {
                    Text(duration)
                        .font(.system(size: 10).monospacedDigit())
                        .foregroundStyle(.tertiary)
                        .layoutPriority(1)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(entry.kind == .thinking ? "点开看思考内容" : (entry.isExpandable ? "点开看结果" : ""))
    }

    private var titleColor: AnyShapeStyle {
        entry.status == .failed ? AnyShapeStyle(.orange) : AnyShapeStyle(.primary)
    }

    private var detailBox: some View {
        Text(entry.detail)
            .font(.system(size: 10.5))
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .textSelection(.enabled)
            .padding(8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 6).fill(Color.secondary.opacity(0.08)))
    }
}
