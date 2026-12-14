import SwiftUI
import MangoYCore

/// 右栏：检查器 + Agent 位。
/// 两条取舍（2026-12-14 boss 反馈后定）：
/// 1. **窄**（248）+ `.ultraThinMaterial`——底下的画布透出来，别做成一块实心墙；
/// 2. **Agent 区默认折叠成一行**，点开才展开——现在里面没东西，长期占版面就是把画布挤小。
struct InspectorPane: View {
    @EnvironmentObject private var model: WorkspaceModel
    @EnvironmentObject private var session: AgentSession
    @Environment(\.colorScheme) private var colorScheme
    @State private var agentExpanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("检查器")
                .font(.system(size: 12, weight: .medium))

            if let canvas = model.canvas {
                section("画布") {
                    row("标题", canvas.title)
                    row("尺寸", "\(Int(canvas.size.width))×\(Int(canvas.size.height))")
                    row("内容块", "\(model.blocks.count)/\(CanvasDefaults.blockLimit)")
                    row("关系", "\(model.store.relations(in: canvas.id).count)")
                }

                section("选中") {
                    if model.selection.isEmpty {
                        Text("未选中块")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                    } else {
                        row("块", "\(model.selection.count)")
                        ForEach(model.selectedBlocks.prefix(4)) { block in
                            Text(displayName(block))
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        if model.selectedBlocks.count > 4 {
                            Text("…还有 \(model.selectedBlocks.count - 4) 个")
                                .font(.system(size: 11))
                                .foregroundStyle(.tertiary)
                        }
                    }
                }

                if let block = model.singleSelectedBlock {
                    appearanceSection(block)
                }

                section("标签") {
                    let tags = model.store.tags(of: canvas.id)
                    Text(tags.isEmpty ? "还没有标签" : tags.map(\.name).joined(separator: " · "))
                        .font(.system(size: 12))
                        .foregroundStyle(tags.isEmpty ? .secondary : .primary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else {
                Text("未打开画布")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }

            Divider()

            agentSection

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.ultraThinMaterial)
    }

    // MARK: - 外观（P1.7）

    /// 颜色只在检查器改，块上不挂取色器：块上已经有一个 ⋯，再堆一排色点就把画布变成工具栏了。
    private func appearanceSection(_ block: Block) -> some View {
        section("外观") {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 4) {
                    ForEach(BlockShape.allCases, id: \.self) { shape in
                        shapeButton(shape, selected: block.style.shape == shape) {
                            var style = block.style
                            style.shape = shape
                            model.setStyle(style)
                        }
                    }
                    Spacer(minLength: 0)
                }

                HStack(spacing: 5) {
                    ForEach(BlockTint.allCases, id: \.self) { tint in
                        tintSwatch(tint, selected: block.style.tint == tint) {
                            var style = block.style
                            style.tint = tint
                            model.setStyle(style)
                        }
                    }
                    Spacer(minLength: 0)
                }

                HStack(spacing: 6) {
                    Picker("", selection: Binding(
                        get: { block.style.fontScale },
                        set: { value in
                            var style = block.style
                            style.fontScale = value
                            model.setStyle(style)
                        }
                    )) {
                        Text("小").tag(FontScale.small)
                        Text("中").tag(FontScale.medium)
                        Text("大").tag(FontScale.large)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()

                    HStack(spacing: 2) {
                        ForEach(BlockAlign.allCases, id: \.self) { align in
                            alignButton(align, selected: block.style.align == align) {
                                var style = block.style
                                style.align = align
                                model.setStyle(style)
                            }
                        }
                    }
                }

                HStack(spacing: 6) {
                    Button {
                        model.sendBackward()
                    } label: {
                        Label("后移", systemImage: "square.2.layers.3d.bottom.filled")
                            .font(.system(size: 11))
                    }
                    .buttonStyle(.borderless)
                    Button {
                        model.bringForward()
                    } label: {
                        Label("前移", systemImage: "square.2.layers.3d.top.filled")
                            .font(.system(size: 11))
                    }
                    .buttonStyle(.borderless)
                    Spacer(minLength: 0)
                }
                .foregroundStyle(.secondary)
            }
        }
    }

    private func shapeButton(_ shape: BlockShape, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: shapeSymbol(shape))
                .font(.system(size: 12))
                .frame(width: 26, height: 22)
                .background(
                    RoundedRectangle(cornerRadius: 5)
                        .fill(selected ? Color.accentColor.opacity(0.18) : Color.secondary.opacity(0.08))
                )
                .foregroundStyle(selected ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.secondary))
        }
        .buttonStyle(.plain)
        .help(shapeName(shape))
    }

    private func tintSwatch(_ tint: BlockTint, selected: Bool, action: @escaping () -> Void) -> some View {
        let palette = BlockAppearance.palette(tint, dark: colorScheme == .dark)
        return Button(action: action) {
            Circle()
                .fill(palette.background)
                .overlay(Circle().strokeBorder(palette.border, lineWidth: 1))
                .overlay(Circle().fill(palette.accent).frame(width: 5, height: 5))
                .frame(width: 17, height: 17)
                .overlay(
                    Circle().strokeBorder(
                        selected ? Color.accentColor : Color.clear,
                        lineWidth: 1.5
                    ).padding(-2)
                )
        }
        .buttonStyle(.plain)
        .help(tintName(tint))
    }

    private func alignButton(_ align: BlockAlign, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: alignSymbol(align))
                .font(.system(size: 11))
                .frame(width: 22, height: 20)
                .background(
                    RoundedRectangle(cornerRadius: 4)
                        .fill(selected ? Color.accentColor.opacity(0.18) : Color.clear)
                )
                .foregroundStyle(selected ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.secondary))
        }
        .buttonStyle(.plain)
        .help(alignName(align))
    }

    private func shapeSymbol(_ shape: BlockShape) -> String {
        switch shape {
        case .card: return "rectangle"
        case .note: return "note.text"
        case .quote: return "text.quote"
        case .pill: return "capsule"
        case .code: return "chevron.left.forwardslash.chevron.right"
        }
    }

    private func shapeName(_ shape: BlockShape) -> String {
        switch shape {
        case .card: return "卡片"
        case .note: return "便签"
        case .quote: return "引述"
        case .pill: return "胶囊"
        case .code: return "代码"
        }
    }

    private func tintName(_ tint: BlockTint) -> String {
        switch tint {
        case .plain: return "跟随系统"
        case .sand: return "沙"
        case .sage: return "苔"
        case .rose: return "玫瑰"
        case .sky: return "天"
        case .violet: return "紫"
        case .graphite: return "石墨"
        }
    }

    private func alignName(_ align: BlockAlign) -> String {
        switch align {
        case .leading: return "左对齐"
        case .center: return "居中"
        case .trailing: return "右对齐"
        }
    }

    private func alignSymbol(_ align: BlockAlign) -> String {
        switch align {
        case .leading: return "text.alignleft"
        case .center: return "text.aligncenter"
        case .trailing: return "text.alignright"
        }
    }

    // MARK: - Agent 位（P2 §6.2：步骤条 + 计数 + 取消 + 成本）

    private var agentSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                withAnimation(.easeInOut(duration: 0.15)) { agentExpanded.toggle() }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "sparkles")
                        .font(.system(size: 11))
                    Text("Agent")
                        .font(.system(size: 12, weight: .medium))
                    if session.isRunning {
                        ProgressView().controlSize(.mini)
                    }
                    Spacer(minLength: 0)
                    Image(systemName: agentExpanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 9))
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)

            if agentExpanded {
                Text(headerLine)
                    .font(.system(size: 10))
                    .foregroundStyle(.tertiary)
                ForEach(session.steps) { step in
                    stepRow(step)
                }
                Divider()
                totals
                if let notice = session.notice, !session.isRunning {
                    Text(notice)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let failure = session.failure, !session.isRunning {
                    // 取消不是故障：同样的位置、同样的字，但不该染成告警色
                    Text(failure)
                        .font(.system(size: 11))
                        .foregroundStyle(session.phase == .cancelled ? AnyShapeStyle(.secondary)
                                                                     : AnyShapeStyle(.orange))
                        .fixedSize(horizontal: false, vertical: true)
                }
                if session.isRunning {
                    Button("停止生成") { session.cancel() }
                        .buttonStyle(.borderless)
                        .font(.system(size: 11))
                }
            }
        }
        .onChange(of: session.phase) { _, phase in
            // 一开始跑就展开：进度只在这一栏动，画布在落块前保持原样
            if phase == .running || phase == .failed { agentExpanded = true }
        }
    }

    private var headerLine: String {
        let model = session.model == .flash ? "flash" : "pro"
        return "\(model) · 思考\(session.thinking.displayName)" + (session.inputLabel.isEmpty ? "" : " · 输入判定「\(session.inputLabel)」")
    }

    private func stepRow(_ step: AgentSession.Step) -> some View {
        HStack(alignment: .top, spacing: 6) {
            symbol(for: step.state)
                .font(.system(size: 10))
                .frame(width: 12)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 4) {
                    Text("\(stepNumber(step.id)) \(step.title)")
                        .font(.system(size: 11))
                    Spacer(minLength: 0)
                    if let seconds = step.seconds {
                        Text(String(format: "%.1fs", seconds))
                            .font(.system(size: 10).monospacedDigit())
                            .foregroundStyle(.tertiary)
                    }
                }
                if !step.detail.isEmpty {
                    Text(step.detail)
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                if case .failed(let why) = step.state {
                    Text(why)
                        .font(.system(size: 10))
                        .foregroundStyle(.orange)
                        .lineLimit(3)
                }
            }
        }
    }

    private func stepNumber(_ index: Int) -> String {
        ["⓪", "①", "②", "③", "④", "⑤"][safe: index] ?? "·"
    }

    private func symbol(for state: AgentSession.Step.State) -> some View {
        switch state {
        case .pending: return Image(systemName: "circle.dotted").foregroundStyle(.tertiary)
        case .running: return Image(systemName: "circle.hexagongrid.fill").foregroundStyle(.tint)
        case .done: return Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
        case .skipped: return Image(systemName: "minus.circle").foregroundStyle(.tertiary)
        case .failed: return Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.orange)
        }
    }

    private var totals: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("合计 \(String(format: "%.1f", session.elapsed))s · in \(session.usage.promptTokens) / out \(session.usage.completionTokens)")
                .font(.system(size: 10).monospacedDigit())
                .foregroundStyle(.secondary)
            Text("≈ ¥\(String(format: "%.3f", session.costYuan))" + (session.usage.cachedPromptTokens > 0 ? " · 缓存命中 \(session.usage.cachedPromptTokens)" : ""))
                .font(.system(size: 10).monospacedDigit())
                .foregroundStyle(.tertiary)
            if let reasoning = session.reasoning, !reasoning.isEmpty {
                Text(reasoning)
                    .font(.system(size: 10))
                    .foregroundStyle(.tertiary)
                    .lineLimit(3)
            }
        }
    }

    private func displayName(_ block: Block) -> String {
        if let title = block.title, !title.isEmpty { return title }
        return block.text.isEmpty ? "（空文本块）" : String(block.text.prefix(16))
    }

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)
            content()
        }
    }

    private func row(_ label: String, _ value: String) -> some View {
        HStack(spacing: 8) {
            Text(label)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
            Spacer(minLength: 0)
            Text(value)
                .font(.system(size: 12).monospacedDigit())
                .lineLimit(1)
                .truncationMode(.middle)
        }
    }
}


private extension Array {
    subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}
