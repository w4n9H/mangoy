import Foundation

public struct Canvas: Hashable, Sendable, Codable, Identifiable {
    public var id: CanvasID
    public var title: String
    public var size: Size
    public var createdAt: Date
    public var updatedAt: Date
    public var archived: Bool

    public init(
        id: CanvasID = CanvasID(),
        title: String,
        size: Size = Size(CanvasDefaults.size),
        createdAt: Date = Date(),
        updatedAt: Date = Date(),
        archived: Bool = false
    ) {
        self.id = id
        self.title = title
        self.size = size
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.archived = archived
    }
}

public enum BlockKind: String, Hashable, Sendable, Codable, CaseIterable {
    case text
    case webSummary
    case docSummary
    case group
}

/// 块的外观（P1.7）。**只影响绘制，不参与内容语义**；但必须进事件流——
/// 否则换台机器打开就不是同一张画布了。
public struct BlockStyle: Hashable, Sendable, Codable {
    public var shape: BlockShape
    public var tint: BlockTint
    public var fontScale: FontScale
    public var align: BlockAlign

    public static let `default` = BlockStyle(shape: .card, tint: .plain, fontScale: .medium, align: .leading)

    public init(
        shape: BlockShape = .card,
        tint: BlockTint = .plain,
        fontScale: FontScale = .medium,
        align: BlockAlign = .leading
    ) {
        self.shape = shape
        self.tint = tint
        self.fontScale = fontScale
        self.align = align
    }
}

public enum BlockShape: String, Hashable, Sendable, Codable, CaseIterable {
    case card      // 圆角矩形（默认）
    case note      // 便签：左侧色条 + 轻微倾斜角
    case quote     // 引述：左侧竖线 + 斜体正文
    case pill      // 胶囊：大圆角，适合短标签
    case code      // 代码：深底等宽
}

public enum BlockTint: String, Hashable, Sendable, Codable, CaseIterable {
    case plain
    case sand
    case sage
    case rose
    case sky
    case violet
    case graphite
}

public enum FontScale: String, Hashable, Sendable, Codable, CaseIterable {
    case small
    case medium
    case large

    /// 与画布 zoom 相乘，二者独立
    public var multiplier: CGFloat {
        switch self {
        case .small: return 0.86
        case .medium: return 1
        case .large: return 1.22
        }
    }
}

public enum BlockAlign: String, Hashable, Sendable, Codable, CaseIterable {
    case leading
    case center
    case trailing
}

public struct Block: Hashable, Sendable, Codable, Identifiable {
    public var id: BlockID
    public var canvasID: CanvasID
    public var kind: BlockKind
    public var frame: Frame
    /// 网页摘要 / 文档摘要的标题行；纯文本块为 nil。
    public var title: String?
    public var text: String
    public var sourceID: SourceID?
    public var groupID: BlockID?
    public var z: Int
    /// P1.7 外观。老事件流里没有这个键，解码兜底成 `.default`。
    public var style: BlockStyle

    public init(
        id: BlockID = BlockID(),
        canvasID: CanvasID,
        kind: BlockKind,
        frame: Frame,
        title: String? = nil,
        text: String = "",
        sourceID: SourceID? = nil,
        groupID: BlockID? = nil,
        z: Int = 0,
        style: BlockStyle = .default
    ) {
        self.id = id
        self.canvasID = canvasID
        self.kind = kind
        self.frame = frame
        self.title = title
        self.text = text
        self.sourceID = sourceID
        self.groupID = groupID
        self.z = z
        self.style = style
    }

    /// 超过 maxBlockText 的正文按 P1 §5.3 截断入库（全文落 blob 是 P1.5 的事）。
    public static func clampText(_ text: String) -> (text: String, kept: Int, truncated: Bool) {
        guard text.count > CanvasDefaults.maxBlockText else {
            return (text, text.count, false)
        }
        let kept = String(text.prefix(CanvasDefaults.maxBlockText))
        return (kept, kept.count, true)
    }
}

extension Block {
    enum CodingKeys: String, CodingKey {
        case id, canvasID, kind, frame, title, text, sourceID, groupID, z, style
    }

    /// 手写而不是合成：合成解码要求 `style` 键**存在**，磁盘上 P1.6 及以前的
    /// 事件流里没有它 → 打开旧画布直接失败。这不是迁移问题，是"老数据必须还能开"。
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(BlockID.self, forKey: .id)
        canvasID = try c.decode(CanvasID.self, forKey: .canvasID)
        kind = try c.decode(BlockKind.self, forKey: .kind)
        frame = try c.decode(Frame.self, forKey: .frame)
        title = try c.decodeIfPresent(String.self, forKey: .title)
        text = try c.decodeIfPresent(String.self, forKey: .text) ?? ""
        sourceID = try c.decodeIfPresent(SourceID.self, forKey: .sourceID)
        groupID = try c.decodeIfPresent(BlockID.self, forKey: .groupID)
        z = try c.decodeIfPresent(Int.self, forKey: .z) ?? 0
        style = try c.decodeIfPresent(BlockStyle.self, forKey: .style) ?? .default
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(canvasID, forKey: .canvasID)
        try c.encode(kind, forKey: .kind)
        try c.encode(frame, forKey: .frame)
        try c.encodeIfPresent(title, forKey: .title)
        try c.encode(text, forKey: .text)
        try c.encodeIfPresent(sourceID, forKey: .sourceID)
        try c.encodeIfPresent(groupID, forKey: .groupID)
        try c.encode(z, forKey: .z)
        try c.encode(style, forKey: .style)
    }
}

public enum SourceKind: String, Hashable, Sendable, Codable {
    case web
    case file
    case manual
}

public struct Source: Hashable, Sendable, Codable {
    public var id: SourceID
    public var kind: SourceKind
    public var title: String
    public var url: String?
    public var path: String?
    public var capturedAt: Date

    public init(
        id: SourceID = SourceID(),
        kind: SourceKind,
        title: String,
        url: String? = nil,
        path: String? = nil,
        capturedAt: Date = Date()
    ) {
        self.id = id
        self.kind = kind
        self.title = title
        self.url = url
        self.path = path
        self.capturedAt = capturedAt
    }
}

public enum RelationLabel: String, Hashable, Sendable, Codable, CaseIterable {
    case supports
    case cites
    case contrasts
    case extends
}

public struct Relation: Hashable, Sendable, Codable, Identifiable {
    public var id: RelationID
    public var canvasID: CanvasID
    public var from: BlockID
    public var to: BlockID
    public var label: RelationLabel
    public var bidirectional: Bool

    public init(
        id: RelationID = RelationID(),
        canvasID: CanvasID,
        from: BlockID,
        to: BlockID,
        label: RelationLabel,
        bidirectional: Bool = false
    ) {
        self.id = id
        self.canvasID = canvasID
        self.from = from
        self.to = to
        self.label = label
        self.bidirectional = bidirectional
    }
}

public struct Tag: Hashable, Sendable, Codable, Identifiable {
    public var id: TagID
    public var name: String

    public init(id: TagID = TagID(), name: String) {
        self.id = id
        self.name = name
    }
}

/// P4 §4.2 跨画布显式关联（Graph 的实线）。和块关系同族但对象是画布：
/// 关系仍是画布内（`Relation`），跨画布只认这张表。
public struct CanvasLink: Hashable, Sendable, Codable, Identifiable {
    public var id: CanvasLinkID
    public var from: CanvasID
    public var to: CanvasID
    public var label: RelationLabel
    public var bidirectional: Bool
    public var createdAt: Date

    public init(
        id: CanvasLinkID = CanvasLinkID(),
        from: CanvasID,
        to: CanvasID,
        label: RelationLabel,
        bidirectional: Bool = false,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.from = from
        self.to = to
        self.label = label
        self.bidirectional = bidirectional
        self.createdAt = createdAt
    }
}
