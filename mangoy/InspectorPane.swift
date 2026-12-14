import SwiftUI
import MangoYCore

/// 右栏：检查器 + Agent 位。
/// 两条取舍（2026-12-14 boss 反馈后定）：
/// 1. **窄**（248）+ `.ultraThinMaterial`——底下的画布透出来，别做成一块实心墙；
/// 2. **Agent 区默认折叠成一行**，点开才展开——现在里面没东西，长期占版面就是把画布挤小。
struct InspectorPane: View {
    @EnvironmentObject private var model: WorkspaceModel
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

    // MARK: - Agent 位（默认只有一行）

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
                    Text("P2")
                        .font(.system(size: 9))
                        .padding(.horizontal, 4)
                        .padding(.vertical, 1)
                        .background(Capsule().fill(Color.secondary.opacity(0.15)))
                    Spacer(minLength: 0)
                    Image(systemName: agentExpanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 9))
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)

            if agentExpanded {
                Text("生成过程、工具步骤、来源与撤销会出现在这里。P2 接入后成为这张画布的持续会话。")
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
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
