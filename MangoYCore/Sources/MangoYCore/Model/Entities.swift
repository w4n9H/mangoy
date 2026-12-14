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

    public init(
        id: BlockID = BlockID(),
        canvasID: CanvasID,
        kind: BlockKind,
        frame: Frame,
        title: String? = nil,
        text: String = "",
        sourceID: SourceID? = nil,
        groupID: BlockID? = nil,
        z: Int = 0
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
