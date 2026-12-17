import Foundation

/// 由事件流推导出来的完整内存状态。**它永远不是真相**（真相是 JSONL），随时可由事件重放重建。
public struct CanvasState: Sendable {
    public var canvases: [CanvasID: Canvas] = [:]
    public var blocks: [BlockID: Block] = [:]
    public var relations: [RelationID: Relation] = [:]
    public var sources: [SourceID: Source] = [:]
    public var tags: [TagID: Tag] = [:]
    public var tagsByCanvas: [CanvasID: Set<TagID>] = [:]
    /// P4 §4.2：跨画布显式关联（全局对象，不由某张画布独占）
    public var canvasLinks: [CanvasLinkID: CanvasLink] = [:]
    public var lastSeqByCanvas: [CanvasID: Int] = [:]

    public init() {}

    public func blocks(in canvasID: CanvasID) -> [Block] {
        blocks.values
            .filter { $0.canvasID == canvasID }
            .sorted { ($0.z, $0.id.raw.uuidString) < ($1.z, $1.id.raw.uuidString) }
    }

    public func relations(in canvasID: CanvasID) -> [Relation] {
        relations.values.filter { $0.canvasID == canvasID }
    }

    public func tags(of canvasID: CanvasID) -> [Tag] {
        (tagsByCanvas[canvasID] ?? []).compactMap { tags[$0] }.sorted { $0.name < $1.name }
    }

    public func tag(named name: String) -> Tag? {
        tags.values.first { $0.name == name }
    }

    public func relations(touching blockID: BlockID) -> [Relation] {
        relations.values.filter { $0.from == blockID || $0.to == blockID }
    }
}

extension CanvasState {
    /// 单条事件折叠。**只看事件、不看命令**——重放与实时更新因此是同一套逻辑。
    public mutating func apply(_ event: Event) {
        let canvasID = event.op.canvasID
        switch event.op {
        case .canvasCreate(let canvas):
            canvases[canvas.id] = canvas
            tagsByCanvas[canvas.id] = tagsByCanvas[canvas.id] ?? []

        case .canvasRename(let id, let title):
            canvases[id]?.title = title
            touch(id, at: event.ts)

        case .canvasResize(let id, let size):
            canvases[id]?.size = size
            touch(id, at: event.ts)

        case .canvasArchive(let id, let archived):
            canvases[id]?.archived = archived
            touch(id, at: event.ts)

        case .canvasDelete(let id):
            for blockID in blocks.filter({ $0.value.canvasID == id }).map(\.key) {
                blocks.removeValue(forKey: blockID)
            }
            for relationID in relations.filter({ $0.value.canvasID == id }).map(\.key) {
                relations.removeValue(forKey: relationID)
            }
            tagsByCanvas[id] = nil
            lastSeqByCanvas[id] = nil
            canvases[id] = nil
            // 删一张画布，挂在它两端的显式关联一起消失（不另发事件）
            for linkID in canvasLinks.filter({ $0.value.from == id || $0.value.to == id }).map(\.key) {
                canvasLinks.removeValue(forKey: linkID)
            }

        case .blockAdd(let block, let source):
            blocks[block.id] = block
            if let source {
                sources[source.id] = source
            }
            touch(block.canvasID, at: event.ts)

        case .blockTitle(let id, let title):
            blocks[id]?.title = title
            if let canvasID = blocks[id]?.canvasID { touch(canvasID, at: event.ts) }

        case .blockText(let id, let text):
            blocks[id]?.text = text
            if let canvasID = blocks[id]?.canvasID { touch(canvasID, at: event.ts) }

        case .blockStyle(let id, let style):
            blocks[id]?.style = style
            if let canvasID = blocks[id]?.canvasID { touch(canvasID, at: event.ts) }

        case .blockZ(let updates):
            for update in updates {
                guard var block = blocks[update.id] else { continue }
                block.z = update.z
                blocks[update.id] = block
                touch(block.canvasID, at: event.ts)
            }

        case .blockFrames(let updates):
            for update in updates {
                guard var block = blocks[update.id] else { continue }
                block.frame = update.frame
                blocks[update.id] = block
                touch(block.canvasID, at: event.ts)
            }

        case .blockDelete(let ids):
            var touched: Set<CanvasID> = []
            for blockID in ids {
                if let block = blocks.removeValue(forKey: blockID) {
                    touched.insert(block.canvasID)
                }
                for relationID in relations.filter({ $0.value.from == blockID || $0.value.to == blockID }).map(\.key) {
                    relations.removeValue(forKey: relationID)
                }
            }
            for id in touched { touch(id, at: event.ts) }

        case .blockGroup(let ids, let group):
            for blockID in ids {
                blocks[blockID]?.groupID = group
                if let canvasID = blocks[blockID]?.canvasID { touch(canvasID, at: event.ts) }
            }

        case .relationAdd(let relation):
            relations[relation.id] = relation
            touch(relation.canvasID, at: event.ts)

        case .relationDelete(let id):
            if let relation = relations.removeValue(forKey: id) {
                touch(relation.canvasID, at: event.ts)
            }

        case .canvasLink(let link):
            canvasLinks[link.id] = link
            touch(link.from, at: event.ts)

        case .canvasUnlink(let id):
            if let link = canvasLinks.removeValue(forKey: id) {
                touch(link.from, at: event.ts)
            }

        case .tagCreate(let tag):
            tags[tag.id] = tag

        case .tagsSet(let id, let tagIDs):
            tagsByCanvas[id] = Set(tagIDs)
            touch(id, at: event.ts)

        case .tagRename(let id, let name):
            if var tag = tags[id] {
                tag.name = name
                tags[id] = tag
            }

        case .tagMerge(let from, let to):
            guard from != to, tags[to] != nil else { break }
            for canvasID in tagsByCanvas.keys {
                guard var set = tagsByCanvas[canvasID], set.contains(from) else { continue }
                set.remove(from)
                set.insert(to)
                tagsByCanvas[canvasID] = set
            }
            tags.removeValue(forKey: from)

        case .undo, .redo:
            break  // 只影响"跳过哪些 ChangeSet"，由重放器处理
        }

        if let canvasID, let seq = lastSeqByCanvas[canvasID] {
            lastSeqByCanvas[canvasID] = max(seq, event.seq)
        } else if let canvasID {
            lastSeqByCanvas[canvasID] = event.seq
        }
    }

    private mutating func touch(_ id: CanvasID, at ts: Date) {
        guard var canvas = canvases[id] else { return }
        canvas.updatedAt = ts
        canvases[id] = canvas
    }

    /// 标签库与投影同口径：只留被画布引用着的标签（删画布/撤销/换标签后清孤儿）。
    /// **只在整批事件折完之后调**——`tagCreate` 与 `tagsSet` 分两条事件，中途清会误删刚建的。
    internal mutating func pruneUnreferencedTags() {
        let referenced = Set(tagsByCanvas.values.flatMap { $0 })
        for id in tags.keys where !referenced.contains(id) {
            tags.removeValue(forKey: id)
        }
    }

    /// 重放收尾：清掉指向不存在画布的关联（多画布事件流回放顺序不固定时可能残留）。
    /// 不写事件——投影/状态都只是真相的折叠结果。
    public mutating func pruneDanglingCanvasLinks() {
        for linkID in canvasLinks.filter({ canvases[$0.value.from] == nil || canvases[$0.value.to] == nil }).map(\.key) {
            canvasLinks.removeValue(forKey: linkID)
        }
    }
}

extension EventOp {
    /// 事件归属于哪张画布（tag.create 这类全局事件返回 nil）。
    var canvasID: CanvasID? {
        switch self {
        case .canvasCreate(let canvas): return canvas.id
        case .canvasRename(let id, _), .canvasResize(let id, _), .canvasArchive(let id, _), .canvasDelete(let id):
            return id
        case .blockAdd(let block, _): return block.canvasID
        case .blockTitle, .blockText, .blockStyle:
            return nil  // 由 reducer 从块反查，事件本身不必带
        case .blockFrames, .blockZ, .blockDelete, .blockGroup:
            return nil
        case .relationAdd(let relation): return relation.canvasID
        case .relationDelete: return nil
        case .canvasLink(let link): return link.from
        case .canvasUnlink: return nil
        case .tagCreate: return nil
        case .tagsSet(let id, _): return id
        case .tagRename, .tagMerge: return nil
        case .undo, .redo: return nil
        }
    }

    /// 跨画布的全局标签变更：撤销/重做不能只重建单张画布（会留下别的画布上的旧标签引用）
    public var isGlobalTagOp: Bool {
        switch self {
        case .tagRename, .tagMerge: return true
        default: return false
        }
    }

    /// 标签对象本身的创建（全局事实）：撤销"给画布打标签"只撤挂载，标签库里的对象按引用计数回收
    public var isTagCreate: Bool {
        if case .tagCreate = self { return true }
        return false
    }

    /// 撤销/重做记账事件本身（不改变业务状态，只改变"跳过哪些 ChangeSet"）
    public var isBookkeeping: Bool {
        switch self {
        case .undo, .redo: return true
        default: return false
        }
    }

    /// 撤销/重做指向的 ChangeSet
    public var bookkeepingTarget: UUID? {
        switch self {
        case .undo(let target), .redo(let target): return target
        default: return nil
        }
    }
}
