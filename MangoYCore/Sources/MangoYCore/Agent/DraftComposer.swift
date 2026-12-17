import Foundation

/// 一份来源（落块时要挂到 `Block.sourceID` 上）。`index` 是它在本次素材里的位置。
public struct DraftSource: Hashable, Sendable {
    public enum Kind: String, Hashable, Sendable {
        case web
        case file
    }

    public var kind: Kind
    public var title: String
    public var url: String?
    public var localPath: String?

    public init(kind: Kind, title: String, url: String? = nil, localPath: String? = nil) {
        self.kind = kind
        self.title = title
        self.url = url
        self.localPath = localPath
    }

    /// 正文里出现这个串就当"这段出自它"
    var matchKeys: [String] {
        var keys: [String] = []
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.count >= 2 { keys.append(trimmed) }
        if let host = url.flatMap({ URL(string: $0)?.host }), !host.isEmpty { keys.append(host) }
        return keys
    }
}

public struct PlannedBlock: Hashable, Sendable {
    public var title: String?
    public var text: String
    public var kind: BlockKind
    public var style: BlockStyle
    /// 指回 `DraftComposer.plan(sources:)` 的下标
    public var sourceIndex: Int?
}

public struct PlannedRelation: Hashable, Sendable {
    public var from: Int
    public var to: Int
    public var label: RelationLabel

    public init(from: Int, to: Int, label: RelationLabel) {
        self.from = from
        self.to = to
        self.label = label
    }
}

/// `CanvasDraft` → 可落块的东西（块 + 关系 + 排版）。**纯函数**：不碰 store、不碰视图。
///
/// 外观规则只关心三处（§6.3 / §4.4）：lead 用强调色 `violet`；citation 固定 `code/graphite/small`；
/// 其它块用模型给的样子。**模型不决定坐标**，坐标一律来自 `CanvasLayoutPacker`。
public enum DraftComposer {

    public struct Plan: Hashable, Sendable {
        public var title: String
        public var tags: [String]
        public var size: Size
        /// 原稿的分区：第二趟量高后要拿它重排（顺序/列数必须与第一趟一致）
        public var sections: [CanvasDraft.Section]
        public var blocks: [PlannedBlock]
        public var relations: [PlannedRelation]
        public var layout: CanvasLayoutPacker.Result
    }

    public static func plan(_ draft: CanvasDraft,
                            canvasSize: Size = Size(CanvasDefaults.size),
                            sources: [DraftSource] = [],
                            measuredHeights: [CGFloat]? = nil) -> Plan {
        // 内容多到装不下就把画布撑大（不缩字号、不压重叠、不砍块）
        let size = CanvasLayoutPacker.fittedCanvas(sections: draft.sections, desired: canvasSize)
        let layout = CanvasLayoutPacker.pack(sections: draft.sections,
                                             canvas: size,
                                             measuredHeights: measuredHeights)
        var blocks: [PlannedBlock] = []
        for (index, section) in draft.sections.enumerated() {
            let split = splitTitle(from: section.text)
            let sourceIndex = sources.count == 1 ? 0 : matchSource(split.text, in: sources)
            blocks.append(PlannedBlock(
                title: split.title,
                text: split.text,
                kind: kind(for: section.role, sourceIndex: sourceIndex, sources: sources),
                style: style(for: section, isLead: index == layout.order.first),
                sourceIndex: sourceIndex
            ))
        }
        return Plan(title: draft.title,
                    tags: draft.tags,
                    size: size,
                    sections: draft.sections,
                    blocks: blocks,
                    relations: draft.relations.map { PlannedRelation(from: $0.from, to: $0.to, label: $0.label) },
                    layout: layout)
    }

    /// 首行是 Markdown 标题（`# 小标题`）就取出来当块标题，正文里去掉那一行 ——
    /// 否则块上会"标题 + 同样内容再当一级标题"重复一遍。
    static func splitTitle(from text: String) -> (title: String?, text: String) {
        var lines = text.components(separatedBy: "\n")
        while let first = lines.first, first.trimmingCharacters(in: .whitespaces).isEmpty {
            lines.removeFirst()
        }
        guard let first = lines.first, first.hasPrefix("#") else { return (nil, text) }
        let heading = first.drop(while: { $0 == "#" }).trimmingCharacters(in: .whitespaces)
        guard !heading.isEmpty, heading.count <= 60 else { return (nil, text) }
        lines.removeFirst()
        var body = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        if body.isEmpty { body = text }
        return (heading, body)
    }

    static func kind(for role: DraftRole, sourceIndex: Int?, sources: [DraftSource]) -> BlockKind {
        if role == .citation { return .text }
        guard let sourceIndex, sources.indices.contains(sourceIndex) else { return .text }
        return sources[sourceIndex].kind == .web ? .webSummary : .docSummary
    }

    static func style(for section: CanvasDraft.Section, isLead: Bool) -> BlockStyle {
        if section.role == .citation {
            return BlockStyle(shape: .code, tint: .graphite, fontScale: .small, align: .leading)
        }
        if isLead {
            // §6.3：第一块是 lead，颜色取 P1 的强调色
            return BlockStyle(shape: .card, tint: .violet, fontScale: .medium, align: .leading)
        }
        return BlockStyle(shape: section.shape, tint: section.tint, fontScale: .medium, align: .leading)
    }

    /// 正文里提到哪个来源的标题/域名就挂哪个；都没提到就不挂（宁可不挂，不挂错）。
    static func matchSource(_ text: String, in sources: [DraftSource]) -> Int? {
        for (index, source) in sources.enumerated() {
            if source.matchKeys.contains(where: { text.localizedCaseInsensitiveContains($0) }) {
                return index
            }
        }
        return nil
    }
}
