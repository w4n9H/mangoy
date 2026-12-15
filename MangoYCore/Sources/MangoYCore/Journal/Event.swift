import Foundation

/// 事件流里的一条记录。**append-only，永不改写、永不删行**（D1）。
/// 撤销不是删掉某条，而是追加一条 `undo` 事件指向它——这样"整组撤销"和"崩溃重放"是同一套逻辑。
public struct Event: Hashable, Sendable {
    public var seq: Int
    public var ts: Date
    public var cs: UUID
    public var origin: Origin
    public var op: EventOp

    public init(seq: Int, ts: Date = Date(), cs: UUID, origin: Origin, op: EventOp) {
        self.seq = seq
        self.ts = ts
        self.cs = cs
        self.origin = origin
        self.op = op
    }
}

public enum EventOp: Hashable, Sendable {
    case canvasCreate(Canvas)
    case canvasRename(CanvasID, String)
    case canvasResize(CanvasID, Size)
    case canvasArchive(CanvasID, Bool)
    case canvasDelete(CanvasID)

    case blockAdd(Block, Source?)
    case blockTitle(BlockID, String?)
    case blockText(BlockID, String)
    case blockStyle(BlockID, BlockStyle)
    case blockFrames([FrameUpdate])
    case blockZ([ZUpdate])
    case blockDelete([BlockID])
    case blockGroup(ids: [BlockID], group: BlockID?)

    case relationAdd(Relation)
    case relationDelete(RelationID)

    /// P4 §4.2：跨画布显式关联（事件记在 `from` 画布的事件流里）
    case canvasLink(CanvasLink)
    case canvasUnlink(CanvasLinkID)

    case tagCreate(Tag)
    case tagsSet(CanvasID, [TagID])
    /// P4 §7：标签重命名/合并（全局标签对象，事件记在首个使用该标签的画布流里）
    case tagRename(TagID, String)
    case tagMerge(from: TagID, to: TagID)

    case undo(UUID)
    case redo(UUID)
}

// MARK: - 序列化

extension EventOp {
    enum PayloadKeys: String, CodingKey {
        case canvas, id, title, size, archived
        case block, source, blocks, ids, group, relation, tag, target, text, style, zs, link
    }

    var name: String {
        switch self {
        case .canvasCreate: return "canvas.create"
        case .canvasRename: return "canvas.rename"
        case .canvasResize: return "canvas.resize"
        case .canvasArchive: return "canvas.archive"
        case .canvasDelete: return "canvas.delete"
        case .blockAdd: return "block.add"
        case .blockTitle: return "block.title"
        case .blockText: return "block.text"
        case .blockStyle: return "block.style"
        case .blockZ: return "block.z"
        case .blockFrames: return "block.frames"
        case .blockDelete: return "block.delete"
        case .blockGroup: return "block.group"
        case .relationAdd: return "relation.add"
        case .relationDelete: return "relation.delete"
        case .canvasLink: return "canvas.link"
        case .canvasUnlink: return "canvas.unlink"
        case .tagCreate: return "tag.create"
        case .tagsSet: return "tags.set"
        case .tagRename: return "tag.rename"
        case .tagMerge: return "tag.merge"
        case .undo: return "undo"
        case .redo: return "redo"
        }
    }

    func encodePayload(into c: inout KeyedEncodingContainer<PayloadKeys>) throws {
        switch self {
        case .canvasCreate(let canvas):
            try c.encode(canvas, forKey: .canvas)
        case .canvasRename(let id, let title):
            try c.encode(id, forKey: .id)
            try c.encode(title, forKey: .title)
        case .canvasResize(let id, let size):
            try c.encode(id, forKey: .id)
            try c.encode(size, forKey: .size)
        case .canvasArchive(let id, let archived):
            try c.encode(id, forKey: .id)
            try c.encode(archived, forKey: .archived)
        case .canvasDelete(let id):
            try c.encode(id, forKey: .id)
        case .blockAdd(let block, let source):
            try c.encode(block, forKey: .block)
            try c.encodeIfPresent(source, forKey: .source)
        case .blockTitle(let id, let title):
            try c.encode(id, forKey: .id)
            try c.encodeIfPresent(title, forKey: .title)
        case .blockText(let id, let text):
            try c.encode(id, forKey: .id)
            try c.encode(text, forKey: .text)
        case .blockStyle(let id, let style):
            try c.encode(id, forKey: .id)
            try c.encode(style, forKey: .style)
        case .blockFrames(let updates):
            try c.encode(updates, forKey: .blocks)
        case .blockZ(let updates):
            try c.encode(updates, forKey: .zs)
        case .blockDelete(let ids):
            try c.encode(ids, forKey: .ids)
        case .blockGroup(let ids, let group):
            try c.encode(ids, forKey: .ids)
            try c.encodeIfPresent(group, forKey: .group)
        case .relationAdd(let relation):
            try c.encode(relation, forKey: .relation)
        case .relationDelete(let id):
            try c.encode(id, forKey: .id)
        case .canvasLink(let link):
            try c.encode(link, forKey: .link)
        case .canvasUnlink(let id):
            try c.encode(id, forKey: .id)
        case .tagCreate(let tag):
            try c.encode(tag, forKey: .tag)
        case .tagsSet(let canvasID, let ids):
            try c.encode(canvasID, forKey: .id)
            try c.encode(ids, forKey: .ids)
        case .tagRename(let id, let name):
            try c.encode(id, forKey: .id)
            try c.encode(name, forKey: .title)
        case .tagMerge(let from, let to):
            try c.encode(from, forKey: .id)
            try c.encode(to, forKey: .target)
        case .undo(let target), .redo(let target):
            try c.encode(target, forKey: .target)
        }
    }

    static func decode(name: String, payload c: KeyedDecodingContainer<PayloadKeys>) throws -> EventOp {
        switch name {
        case "canvas.create":
            return .canvasCreate(try c.decode(Canvas.self, forKey: .canvas))
        case "canvas.rename":
            return .canvasRename(try c.decode(CanvasID.self, forKey: .id), try c.decode(String.self, forKey: .title))
        case "canvas.resize":
            return .canvasResize(try c.decode(CanvasID.self, forKey: .id), try c.decode(Size.self, forKey: .size))
        case "canvas.archive":
            return .canvasArchive(try c.decode(CanvasID.self, forKey: .id), try c.decode(Bool.self, forKey: .archived))
        case "canvas.delete":
            return .canvasDelete(try c.decode(CanvasID.self, forKey: .id))
        case "block.add":
            return .blockAdd(
                try c.decode(Block.self, forKey: .block),
                try c.decodeIfPresent(Source.self, forKey: .source)
            )
        case "block.title":
            return .blockTitle(try c.decode(BlockID.self, forKey: .id), try c.decodeIfPresent(String.self, forKey: .title))
        case "block.text":
            return .blockText(try c.decode(BlockID.self, forKey: .id), try c.decode(String.self, forKey: .text))
        case "block.style":
            return .blockStyle(try c.decode(BlockID.self, forKey: .id), try c.decode(BlockStyle.self, forKey: .style))
        case "block.frames":
            return .blockFrames(try c.decode([FrameUpdate].self, forKey: .blocks))
        case "block.z":
            return .blockZ(try c.decode([ZUpdate].self, forKey: .zs))
        case "block.delete":
            return .blockDelete(try c.decode([BlockID].self, forKey: .ids))
        case "block.group":
            return .blockGroup(
                ids: try c.decode([BlockID].self, forKey: .ids),
                group: try c.decodeIfPresent(BlockID.self, forKey: .group)
            )
        case "relation.add":
            return .relationAdd(try c.decode(Relation.self, forKey: .relation))
        case "relation.delete":
            return .relationDelete(try c.decode(RelationID.self, forKey: .id))
        case "canvas.link":
            return .canvasLink(try c.decode(CanvasLink.self, forKey: .link))
        case "canvas.unlink":
            return .canvasUnlink(try c.decode(CanvasLinkID.self, forKey: .id))
        case "tag.create":
            return .tagCreate(try c.decode(Tag.self, forKey: .tag))
        case "tags.set":
            return .tagsSet(try c.decode(CanvasID.self, forKey: .id), try c.decode([TagID].self, forKey: .ids))
        case "tag.rename":
            return .tagRename(try c.decode(TagID.self, forKey: .id), try c.decode(String.self, forKey: .title))
        case "tag.merge":
            return .tagMerge(
                from: try c.decode(TagID.self, forKey: .id),
                to: try c.decode(TagID.self, forKey: .target)
            )
        case "undo":
            return .undo(try c.decode(UUID.self, forKey: .target))
        case "redo":
            return .redo(try c.decode(UUID.self, forKey: .target))
        default:
            throw DecodingError.dataCorruptedError(
                forKey: .id, in: c, debugDescription: "未知事件类型: \(name)"
            )
        }
    }
}

extension Event: Codable {
    enum Keys: String, CodingKey {
        case seq, ts, cs, origin, op, payload
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        seq = try c.decode(Int.self, forKey: .seq)
        ts = try c.decode(Date.self, forKey: .ts)
        cs = try c.decode(UUID.self, forKey: .cs)
        origin = try c.decode(Origin.self, forKey: .origin)
        let name = try c.decode(String.self, forKey: .op)
        let payload = try c.nestedContainer(keyedBy: EventOp.PayloadKeys.self, forKey: .payload)
        op = try EventOp.decode(name: name, payload: payload)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Keys.self)
        try c.encode(seq, forKey: .seq)
        try c.encode(ts, forKey: .ts)
        try c.encode(cs, forKey: .cs)
        try c.encode(origin, forKey: .origin)
        try c.encode(op.name, forKey: .op)
        var payload = c.nestedContainer(keyedBy: EventOp.PayloadKeys.self, forKey: .payload)
        try op.encodePayload(into: &payload)
    }
}

/// 统一的编解码配置：日期走 ISO8601（带毫秒，JSONL 要能直接读、也要能排同一秒内的先后）。
public enum EventCodec {
    private static let withFraction: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    private static let withoutFraction: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    public static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var c = encoder.singleValueContainer()
            try c.encode(withFraction.string(from: date))
        }
        return encoder
    }

    public static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let raw = try decoder.singleValueContainer().decode(String.self)
            if let date = withFraction.date(from: raw) ?? withoutFraction.date(from: raw) {
                return date
            }
            throw DecodingError.dataCorruptedError(
                in: try decoder.singleValueContainer(),
                debugDescription: "不是合法的 ISO8601 时间: \(raw)"
            )
        }
        return decoder
    }

    public static func encodeLine(_ event: Event) throws -> String {
        String(decoding: try makeEncoder().encode(event), as: UTF8.self)
    }

    public static func decodeLine(_ line: String) throws -> Event {
        try makeDecoder().decode(Event.self, from: Data(line.utf8))
    }
}
