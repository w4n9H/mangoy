import Foundation

/// P1.7 的 Markdown 中间表示：**只描述结构，不涉及任何绘制**。
///
/// 为什么自己写：`MangoYCore` 零外部依赖是硬约束（P1 §3），引 MarkdownUI / swift-markdown
/// 会顺手带进 SwiftUI 或 cmark 二进制。这里只覆盖 P1 用得到的子集，认不出的就按字面当文本——
/// **解析器永远不会抛错**，任何输入都退化成"原样显示"，不能因为一个坏字符让块显示不出来。
public enum MarkdownBlock: Hashable, Sendable {
    case heading(level: Int, inline: [MarkdownInline])
    case paragraph([MarkdownInline])
    case bulletList([MarkdownListItem])
    case orderedList(start: Int, items: [MarkdownListItem])
    /// 引用：按空行切成多段。
    case quote([[MarkdownInline]])
    case codeBlock(language: String?, code: String)
    /// 块级公式（`$$…$$`）。P1 只原样显示 + TeX 标，不渲染。
    case formula(String)
    case rule
}

public struct MarkdownListItem: Hashable, Sendable {
    /// 0…3 级缩进（两个空格一级）。P1 不做嵌套列表模型，只按深度缩进。
    public var depth: Int
    public var inline: [MarkdownInline]
    /// `- [ ]` / `- [x]`：nil = 不是任务项。这块画布是拿来做信息整理的，任务项比表格常用得多。
    public var checked: Bool?

    public init(depth: Int = 0, inline: [MarkdownInline], checked: Bool? = nil) {
        self.depth = depth
        self.inline = inline
        self.checked = checked
    }
}

public indirect enum MarkdownInline: Hashable, Sendable {
    case text(String)
    case strong([MarkdownInline])
    case emphasis([MarkdownInline])
    case code(String)
    case strikethrough([MarkdownInline])
    case link(text: [MarkdownInline], url: String)
    /// 行内公式 `$…$`，同样只原样显示。
    case formula(String)
    /// 段内换行。故意不折成空格：手写块里换行是意图，中文段落靠空格合并反而更难读。
    case softBreak
}

// MARK: - 纯文本

extension MarkdownInline {
    /// 扁平化成可复制 / 可搜索的纯文本（⌘C 复制正文用它，不复制样式）。
    public var plainText: String {
        switch self {
        case .text(let s): return s
        case .code(let s): return s
        case .formula(let s): return s
        case .strong(let children), .emphasis(let children), .strikethrough(let children):
            return children.map(\.plainText).joined()
        case .link(let text, _):
            return text.map(\.plainText).joined()
        case .softBreak:
            return "\n"
        }
    }
}

extension Array where Element == MarkdownInline {
    public var plainText: String { map(\.plainText).joined() }
}

extension MarkdownBlock {
    public var plainText: String {
        switch self {
        case .heading(_, let inline), .paragraph(let inline):
            return inline.plainText
        case .bulletList(let items), .orderedList(_, let items):
            return items.map { $0.inline.plainText }.joined(separator: "\n")
        case .quote(let paragraphs):
            return paragraphs.map(\.plainText).joined(separator: "\n")
        case .codeBlock(_, let code):
            return code
        case .formula(let tex):
            return tex
        case .rule:
            return ""
        }
    }
}
