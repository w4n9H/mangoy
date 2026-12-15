import Foundation

/// 命令层的拒绝原因。**校验在这里做，不靠 UI 拦**——P2 的 Agent 走同一个入口，UI 拦不住的它一样要拦住。
public enum CommandError: Error, Hashable, Sendable {
    case canvasNotFound(CanvasID)
    case blockNotFound(BlockID)
    case relationNotFound(RelationID)
    case tagNotFound(TagID)
    case emptyCanvasTitle
    case invalidCanvasSize(Size)
    case blockLimitReached(limit: Int)
    case frameOutsideCanvas(BlockID)
    case frameTooSmall(BlockID)
    case relationSameBlock
    case relationCrossCanvas
    case relationDuplicate(RelationLabel)
    /// P4 §4.2 跨画布显式关联校验
    case canvasLinkSameCanvas
    case canvasLinkArchived(CanvasID)
    case canvasLinkDuplicate(RelationLabel)
    case canvasLinkNotFound(CanvasLinkID)
    case groupTargetInvalid(BlockID)
    case duplicateTagName(String)
    /// P4 §7 标签重命名/合并
    case emptyTagName
    case emptySelection
    case blocksFromDifferentCanvas
}

extension CommandError: CustomStringConvertible {
    public var description: String {
        switch self {
        case .canvasNotFound(let id): return "画布不存在: \(id)"
        case .blockNotFound(let id): return "块不存在: \(id)"
        case .relationNotFound(let id): return "关系不存在: \(id)"
        case .tagNotFound(let id): return "标签不存在: \(id)"
        case .emptyCanvasTitle: return "画布标题不能为空"
        case .invalidCanvasSize(let s): return "画布尺寸超出允许范围: \(s.width)×\(s.height)"
        case .blockLimitReached(let limit): return "画布块数已达上限 \(limit)"
        case .frameOutsideCanvas(let id): return "块超出画布边界: \(id)"
        case .frameTooSmall(let id): return "块尺寸小于下限（\(Int(Frame.minWidth))×\(Int(Frame.minHeight))）: \(id)"
        case .relationSameBlock: return "关系两端不能是同一个块"
        case .relationCrossCanvas: return "关系两端必须属于同一张画布"
        case .relationDuplicate(let label): return "已存在同标签（\(label.rawValue)）的关系"
        case .canvasLinkSameCanvas: return "画布不能关联到自己"
        case .canvasLinkArchived(let id): return "归档画布不能建立关联: \(id)"
        case .canvasLinkDuplicate(let label): return "这两张画布已有关联（\(label.rawValue)）"
        case .canvasLinkNotFound(let id): return "画布关联不存在: \(id)"
        case .groupTargetInvalid(let id): return "目标不是分组块: \(id)"
        case .duplicateTagName(let name): return "标签已存在: \(name)"
        case .emptyTagName: return "标签名不能为空"
        case .emptySelection: return "没有选中任何块"
        case .blocksFromDifferentCanvas: return "这些块不属于同一张画布"
        }
    }
}

/// 唯一的编辑入口（D2）。UI 与 Agent 都只能发命令，不能直接改状态。
public enum CanvasCommand: Sendable {
    case createCanvas(title: String, size: Size)
    case renameCanvas(CanvasID, String)
    case resizeCanvas(CanvasID, Size)
    case archiveCanvas(CanvasID, Bool)
    case deleteCanvas(CanvasID)
    /// 复制画布：块/关系/分组一键深拷贝，**新 ID 全套**（改副本不影响原件）。
    /// 标签按名字复用，不复制标签对象本身。
    case duplicateCanvas(CanvasID)

    case addBlock(canvas: CanvasID, kind: BlockKind, frame: Frame, title: String?, text: String, source: Source?)
    case renameBlockTitle(BlockID, String?)
    case updateBlockText(BlockID, String)
    /// P1.7：外观**整体覆盖**（不是逐字段改）——一条命令 = 一条事件 = 一次撤销。
    case setBlockStyle(BlockID, BlockStyle)
    case setFrames([FrameUpdate])
    /// 前移/后移：一次动两块，必须合成一条事件（否则一次操作要撤两次）。
    case setZ([ZUpdate])
    case deleteBlocks([BlockID])
    case setGroup(blocks: [BlockID], group: BlockID?)
    /// 复合命令：框住所选块建一个分组块并归组。**一个 ChangeSet**——
    /// 否则一次 Cmd+G 要按两次撤销（建组 + 编组），违反"一次操作一组"。
    case groupBlocks([BlockID])

    case addRelation(from: BlockID, to: BlockID, label: RelationLabel, bidirectional: Bool)
    case deleteRelation(RelationID)

    /// P4 §4.2：跨画布显式关联（事件落 `from` 画布的事件流，撤销也从 `from` 撤）
    case linkCanvases(from: CanvasID, to: CanvasID, label: RelationLabel, bidirectional: Bool)
    case unlinkCanvases(CanvasLinkID)

    /// 覆盖式打标签。传**名字**：同名标签全局复用，store 负责 find-or-create
    /// （标签是跨画布对象，让 UI 先建再传 ID 只会多一步且容易建重复）。
    case setCanvasTags(CanvasID, [String])

    /// P4 §7：标签重命名 / 合并（最小版；一次命令 = 一步撤销）
    case renameTag(TagID, String)
    case mergeTags(from: TagID, into: TagID)
}

/// 一次命令产生的副作用提示（不阻断，只是告诉调用方"我替你改了点什么"）。
public enum Notice: Hashable, Sendable {
    case textTruncated(block: BlockID, kept: Int)
    case canvasSizeClamped(from: Size, to: Size)
}

extension Notice: CustomStringConvertible {
    public var description: String {
        switch self {
        case .textTruncated(_, let kept):
            return "正文超过 \(CanvasDefaults.maxBlockText) 字，已截断到 \(kept) 字"
        case .canvasSizeClamped(let from, let to):
            return "画布尺寸 \(Int(from.width))×\(Int(from.height)) 超出范围，已调整为 \(Int(to.width))×\(Int(to.height))"
        }
    }
}

/// 一次操作的原子结果：变更集 + 新建对象 ID（若有）+ 提示。
public struct ApplyResult: Sendable {
    public let changeSet: ChangeSet
    public let newID: UUID?
    public let notices: [Notice]

    public init(changeSet: ChangeSet, newID: UUID?, notices: [Notice]) {
        self.changeSet = changeSet
        self.newID = newID
        self.notices = notices
    }
}

/// 一组变更（一次拖拽 / 一次 Agent 回合的一步）。撤销的粒度就是它。
public struct ChangeSet: Hashable, Sendable {
    public var id: UUID
    public var canvasID: CanvasID
    public var origin: Origin
    public var intent: String?
    public var ts: Date
    public var events: [Event]

    public init(
        id: UUID = UUID(),
        canvasID: CanvasID,
        origin: Origin,
        intent: String? = nil,
        ts: Date = Date(),
        events: [Event] = []
    ) {
        self.id = id
        self.canvasID = canvasID
        self.origin = origin
        self.intent = intent
        self.ts = ts
        self.events = events
    }
}
