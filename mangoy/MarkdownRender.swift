import SwiftUI
import MangoYCore

/// 把 `MangoYCore` 的 Markdown 中间表示画出来（P1 §7.8 第 3 条）。
/// 纯渲染：不解析、不改状态、不认识块 ID。
struct MarkdownBlocksView: View {
    let blocks: [MarkdownBlock]
    let style: BlockStyle
    let zoom: CGFloat

    private var size: CGFloat { BlockAppearance.baseSize(style.fontScale, zoom: zoom) }
    private var italic: Bool { BlockAppearance.isItalic(style.shape) }
    private var mono: Bool { BlockAppearance.isMonospaced(style.shape) }
    private var textAlignment: TextAlignment {
        switch style.align {
        case .leading: return .leading
        case .center: return .center
        case .trailing: return .trailing
        }
    }
    private var frameAlignment: Alignment {
        switch style.align {
        case .leading: return .leading
        case .center: return .center
        case .trailing: return .trailing
        }
    }

    var body: some View {
        VStack(alignment: style.align == .center ? .center : (style.align == .trailing ? .trailing : .leading),
               spacing: size * 0.55) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { index, block in
                view(for: block, isLast: index == blocks.count - 1)
            }
        }
        .frame(maxWidth: .infinity, alignment: frameAlignment)
    }

    @ViewBuilder
    private func view(for block: MarkdownBlock, isLast: Bool) -> some View {
        switch block {
        case .heading(let level, let inline):
            text(inline)
                .font(.system(size: size * headingRatio(level), weight: .semibold, design: mono ? .monospaced : .default))
                .padding(.top, level <= 2 ? size * 0.2 : 0)

        case .paragraph(let inline):
            text(inline)

        case .bulletList(let items):
            VStack(alignment: .leading, spacing: size * 0.3) {
                ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                    HStack(alignment: .firstTextBaseline, spacing: size * 0.45) {
                        marker(for: item)
                        text(item.inline)
                            .strikethrough(item.checked == true, color: .secondary)
                            .foregroundStyle(item.checked == true ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary))
                    }
                    .padding(.leading, CGFloat(item.depth) * size * 1.1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

        case .orderedList(let start, let items):
            VStack(alignment: .leading, spacing: size * 0.3) {
                ForEach(Array(items.enumerated()), id: \.offset) { offset, item in
                    HStack(alignment: .firstTextBaseline, spacing: size * 0.45) {
                        Text("\(start + offset).")
                            .font(.system(size: size * 0.92, design: .monospaced))
                            .foregroundStyle(.secondary)
                        text(item.inline)
                    }
                    .padding(.leading, CGFloat(item.depth) * size * 1.1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

        case .quote(let paragraphs):
            HStack(alignment: .top, spacing: size * 0.6) {
                // 引述形状本身已有竖线，不然会画两道
                if style.shape != .quote {
                    RoundedRectangle(cornerRadius: 1)
                        .fill(Color.secondary.opacity(0.35))
                        .frame(width: 2)
                }
                VStack(alignment: .leading, spacing: size * 0.4) {
                    ForEach(Array(paragraphs.enumerated()), id: \.offset) { _, paragraph in
                        text(paragraph).foregroundStyle(.secondary)
                    }
                }
            }
            .fixedSize(horizontal: false, vertical: true)

        case .codeBlock(let language, let code):
            VStack(alignment: .leading, spacing: size * 0.3) {
                if let language, !language.isEmpty {
                    Text(language)
                        .font(.system(size: size * 0.78, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
                Text(code)
                    .font(.system(size: size * 0.92, design: .monospaced))
                    .textSelection(.enabled)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(size * 0.5)
            .background(
                RoundedRectangle(cornerRadius: 5)
                    .fill(Color.secondary.opacity(0.12))
            )

        case .formula(let tex):
            // P1 只认不渲染：等宽原样 + TeX 标（真渲染要引依赖，待点头）
            HStack(alignment: .top, spacing: size * 0.4) {
                Text(tex)
                    .font(.system(size: size * 0.95, design: .monospaced))
                    .textSelection(.enabled)
                Text("TeX")
                    .font(.system(size: size * 0.66, weight: .medium, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, size * 0.28)
                    .padding(.vertical, size * 0.1)
                    .background(
                        RoundedRectangle(cornerRadius: 3)
                            .fill(Color.secondary.opacity(0.16))
                    )
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(size * 0.45)
            .background(
                RoundedRectangle(cornerRadius: 5)
                    .fill(Color.secondary.opacity(0.08))
            )

        case .rule:
            Rectangle()
                .fill(Color.secondary.opacity(0.25))
                .frame(height: 1)
                .padding(.vertical, size * 0.2)
        }
    }

    private func text(_ inline: [MarkdownInline]) -> some View {
        Text(MarkdownRender.attributed(inline, size: size))
            .font(.system(size: size, design: mono ? .monospaced : .default))
            .italic(italic)
            .lineSpacing(size * 0.45)
            .multilineTextAlignment(textAlignment)
            .frame(maxWidth: .infinity, alignment: frameAlignment)
    }

    @ViewBuilder
    private func marker(for item: MarkdownListItem) -> some View {
        if let checked = item.checked {
            Image(systemName: checked ? "checkmark.square.fill" : "square")
                .font(.system(size: size * 0.85))
                .foregroundStyle(checked ? AnyShapeStyle(MangoTheme.accent) : AnyShapeStyle(MangoTheme.textSecondary))
        } else {
            Circle()
                .fill(Color.secondary.opacity(0.6))
                .frame(width: size * 0.28, height: size * 0.28)
                .offset(y: -size * 0.12)
        }
    }

    private func headingRatio(_ level: Int) -> CGFloat {
        switch level {
        case 1: return 1.5
        case 2: return 1.32
        case 3: return 1.18
        case 4: return 1.08
        case 5: return 1.0
        default: return 0.94
        }
    }
}

/// 行内样式 → `AttributedString`。
///
/// 粗细/斜体用 `inlinePresentationIntent` 而不是直接设 font：直接设 font 会把内层的
/// 斜体一起覆盖掉（`**粗 *斜* 粗**` 的嵌套就没了）。字号只给代码/公式显式指定。
enum MarkdownRender {
    static func attributed(_ inline: [MarkdownInline], size: CGFloat) -> AttributedString {
        var result = AttributedString()
        for node in inline {
            result.append(convert(node, size: size))
        }
        return result
    }

    private static func convert(_ node: MarkdownInline, size: CGFloat) -> AttributedString {
        switch node {
        case .text(let string):
            return AttributedString(string)

        case .softBreak:
            return AttributedString("\n")

        case .code(let code):
            var run = AttributedString(code)
            run.font = .system(size: size * 0.92, design: .monospaced)
            run.backgroundColor = Color.secondary.opacity(0.16)
            return run

        case .formula(let tex):
            var run = AttributedString(tex)
            run.font = .system(size: size * 0.92, design: .monospaced)
            run.backgroundColor = Color.secondary.opacity(0.12)
            return run

        case .link(let text, _):
            // P1 只渲染样式、不跳转：跳外链是对外动作，得单独设计（§7.8）
            var run = attributed(text, size: size)
            run.foregroundColor = MangoTheme.accentAction
            run.underlineStyle = .single
            return run

        case .strong(let children):
            return applying(attributed(children, size: size), .stronglyEmphasized)

        case .emphasis(let children):
            return applying(attributed(children, size: size), .emphasized)

        case .strikethrough(let children):
            return applying(attributed(children, size: size), .strikethrough)
        }
    }

    /// 合并而不是覆盖：否则外层 `**` 会把内层 `*` 的斜体抹掉。
    private static func applying(_ content: AttributedString, _ intent: InlinePresentationIntent) -> AttributedString {
        var result = content
        for range in result.runs.map(\.range) {
            let existing = result[range].inlinePresentationIntent ?? []
            result[range].inlinePresentationIntent = existing.union(intent)
        }
        return result
    }
}
