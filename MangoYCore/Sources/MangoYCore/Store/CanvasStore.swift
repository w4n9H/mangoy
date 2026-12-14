import Foundation

/// 唯一的内存状态入口（D2）。UI 与 Agent 都只能 `apply(command)`，没有别的写入口。
///
/// 三条不变量：
/// 1. **每条命令恰好产出一次 ChangeSet**（一组事件），撤销的粒度就是它；
/// 2. **状态由事件折叠而来**，不另写一套变更逻辑（重放与实时更新同源）；
/// 3. **撤销是追加事件**（`.undo(target:)`），不是删行（D1）。
@MainActor
public final class CanvasStore {
    public private(set) var state = CanvasState()
    /// 每张画布一条事件流。P1.5 会把它落到 `~/.mangoy/canvases/<id>/events.jsonl`。
    public private(set) var journal: [CanvasID: [Event]] = [:]

    private var undoneChanges: [CanvasID: Set<UUID>] = [:]
    private var undoStacks: [CanvasID: [UUID]] = [:]
    private var redoStacks: [CanvasID: [UUID]] = [:]

    /// nonisolated：构造不碰任何隔离状态，但**默认参数是在非隔离上下文求值的**，
    /// 不标这个的话 `WorkspaceModel(store: CanvasStore())` 的默认值会编不过。
    nonisolated public init() {}

    // MARK: - 读

    public func canvas(_ id: CanvasID) -> Canvas? { state.canvases[id] }
    public func block(_ id: BlockID) -> Block? { state.blocks[id] }
    public func source(_ id: SourceID) -> Source? { state.sources[id] }
    public func relation(_ id: RelationID) -> Relation? { state.relations[id] }

    public func canvases(includingArchived: Bool = false) -> [Canvas] {
        state.canvases.values
            .filter { includingArchived || !$0.archived }
            .sorted { $0.updatedAt > $1.updatedAt }
    }

    public func blocks(in canvasID: CanvasID) -> [Block] { state.blocks(in: canvasID) }
    public func relations(in canvasID: CanvasID) -> [Relation] { state.relations(in: canvasID) }
    public func tags(of canvasID: CanvasID) -> [Tag] { state.tags(of: canvasID) }
    public func events(of canvasID: CanvasID) -> [Event] { journal[canvasID] ?? [] }
    public func canUndo(_ canvasID: CanvasID) -> Bool { !(undoStacks[canvasID] ?? []).isEmpty }
    public func canRedo(_ canvasID: CanvasID) -> Bool { !(redoStacks[canvasID] ?? []).isEmpty }

    // MARK: - 写

    @discardableResult
    public func apply(
        _ command: CanvasCommand,
        origin: Origin = .human,
        intent: String? = nil,
        now: Date = Date()
    ) throws -> ApplyResult {
        let plan = try makePlan(command, now: now)
        var changeSet = ChangeSet(canvasID: plan.canvasID, origin: origin, intent: intent, ts: now)

        var seq = nextSeq(for: plan.canvasID)
        for op in plan.ops {
            changeSet.events.append(Event(seq: seq, ts: now, cs: changeSet.id, origin: origin, op: op))
            seq += 1
        }

        journal[plan.canvasID, default: []].append(contentsOf: changeSet.events)
        for event in changeSet.events {
            state.apply(event)
        }
        state.lastSeqByCanvas[plan.canvasID] = seq - 1
        // ⚠️ 不清 undoneChanges：被撤销过的 ChangeSet 永久跳过，否则之后再 undo 触发的 rebuild
        // 会把它们又折回来（撤销过的内容诈尸）。重做栈清空就够了。
        redoStacks[plan.canvasID] = []
        pushUndo(changeSet.id, for: plan.canvasID)

        return ApplyResult(changeSet: changeSet, newID: plan.newID, notices: plan.notices)
    }

    /// 撤销最近一个 ChangeSet（整组）。没有可撤销的返回 nil。
    @discardableResult
    public func undo(_ canvasID: CanvasID, now: Date = Date()) throws -> ApplyResult? {
        guard var stack = undoStacks[canvasID], let target = stack.last else { return nil }
        stack.removeLast()
        undoStacks[canvasID] = stack
        redoStacks[canvasID, default: []].append(target)
        undoneChanges[canvasID, default: []].insert(target)
        return try appendBookkeeping(op: .undo(target), canvasID: canvasID, now: now)
    }

    @discardableResult
    public func redo(_ canvasID: CanvasID, now: Date = Date()) throws -> ApplyResult? {
        guard var stack = redoStacks[canvasID], let target = stack.last else { return nil }
        stack.removeLast()
        redoStacks[canvasID] = stack
        undoStacks[canvasID, default: []].append(target)
        undoneChanges[canvasID]?.remove(target)
        return try appendBookkeeping(op: .redo(target), canvasID: canvasID, now: now)
    }

    // MARK: - 内部

    private struct Plan {
        var canvasID: CanvasID
        var ops: [EventOp]
        var notices: [Notice] = []
        var newID: UUID?
    }

    private func nextSeq(for canvasID: CanvasID) -> Int {
        (journal[canvasID]?.count ?? 0) + 1
    }

    private func pushUndo(_ id: UUID, for canvasID: CanvasID) {
        var stack = undoStacks[canvasID] ?? []
        stack.append(id)
        if stack.count > CanvasDefaults.undoDepth {
            stack.removeFirst(stack.count - CanvasDefaults.undoDepth)
        }
        undoStacks[canvasID] = stack
    }

    private func appendBookkeeping(op: EventOp, canvasID: CanvasID, now: Date) throws -> ApplyResult {
        var changeSet = ChangeSet(canvasID: canvasID, origin: .human, ts: now)
        let event = Event(seq: nextSeq(for: canvasID), ts: now, cs: changeSet.id, origin: .human, op: op)
        changeSet.events = [event]
        journal[canvasID, default: []].append(event)
        rebuild(canvasID)
        return ApplyResult(changeSet: changeSet, newID: nil, notices: [])
    }

    /// 从事件流重建单张画布的状态，跳过被撤销的 ChangeSet。
    private func rebuild(_ canvasID: CanvasID) {
        state.canvases.removeValue(forKey: canvasID)
        for blockID in state.blocks.filter({ $0.value.canvasID == canvasID }).map(\.key) {
            state.blocks.removeValue(forKey: blockID)
        }
        for relationID in state.relations.filter({ $0.value.canvasID == canvasID }).map(\.key) {
            state.relations.removeValue(forKey: relationID)
        }
        state.tagsByCanvas[canvasID] = nil
        state.lastSeqByCanvas[canvasID] = nil

        let skipped = undoneChanges[canvasID] ?? []
        let events = journal[canvasID] ?? []
        for event in events where !skipped.contains(event.cs) {
            state.apply(event)
        }
        state.lastSeqByCanvas[canvasID] = events.last?.seq ?? 0
    }

    // MARK: - 校验 + 生成事件

    private func makePlan(_ command: CanvasCommand, now: Date) throws -> Plan {
        switch command {
        case .createCanvas(let title, let size):
            let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { throw CommandError.emptyCanvasTitle }
            var notices: [Notice] = []
            let requested = Size(CanvasDefaults.clampSize(size.cgSize))
            if requested != size {
                notices.append(.canvasSizeClamped(from: size, to: requested))
            }
            let canvas = Canvas(title: trimmed, size: requested, createdAt: now, updatedAt: now)
            return Plan(canvasID: canvas.id, ops: [.canvasCreate(canvas)], notices: notices, newID: canvas.id.raw)

        case .renameCanvas(let id, let title):
            guard state.canvases[id] != nil else { throw CommandError.canvasNotFound(id) }
            let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { throw CommandError.emptyCanvasTitle }
            return Plan(canvasID: id, ops: [.canvasRename(id, trimmed)], newID: nil)

        case .resizeCanvas(let id, let size):
            guard state.canvases[id] != nil else { throw CommandError.canvasNotFound(id) }
            let clamped = Size(CanvasDefaults.clampSize(size.cgSize))
            var notices: [Notice] = []
            if clamped != size {
                notices.append(.canvasSizeClamped(from: size, to: clamped))
            }
            return Plan(canvasID: id, ops: [.canvasResize(id, clamped)], notices: notices, newID: nil)

        case .archiveCanvas(let id, let archived):
            guard state.canvases[id] != nil else { throw CommandError.canvasNotFound(id) }
            return Plan(canvasID: id, ops: [.canvasArchive(id, archived)], newID: nil)

        case .deleteCanvas(let id):
            guard state.canvases[id] != nil else { throw CommandError.canvasNotFound(id) }
            return Plan(canvasID: id, ops: [.canvasDelete(id)], newID: nil)

        case .duplicateCanvas(let sourceID):
            guard let source = state.canvases[sourceID] else { throw CommandError.canvasNotFound(sourceID) }
            let copy = Canvas(title: source.title + " 副本", size: source.size, createdAt: now, updatedAt: now)
            var ops: [EventOp] = [.canvasCreate(copy)]

            // 旧 ID → 新 ID 的映射：分组 groupID 与关系两端都靠它重指向
            var blockMap: [BlockID: BlockID] = [:]
            let sourceBlocks = state.blocks(in: sourceID)
            for block in sourceBlocks {
                blockMap[block.id] = BlockID()
            }
            for block in sourceBlocks {
                var cloned = block
                cloned.id = blockMap[block.id]!
                cloned.canvasID = copy.id
                if let groupID = block.groupID {
                    cloned.groupID = blockMap[groupID]
                }
                let source = block.sourceID.flatMap { state.sources[$0] }
                ops.append(.blockAdd(cloned, source))
            }
            for relation in state.relations(in: sourceID) {
                guard let from = blockMap[relation.from], let to = blockMap[relation.to] else { continue }
                let cloned = Relation(
                    canvasID: copy.id,
                    from: from,
                    to: to,
                    label: relation.label,
                    bidirectional: relation.bidirectional
                )
                ops.append(.relationAdd(cloned))
            }
            if let tagIDs = state.tagsByCanvas[sourceID], !tagIDs.isEmpty {
                ops.append(.tagsSet(copy.id, Array(tagIDs)))
            }
            return Plan(canvasID: copy.id, ops: ops, newID: copy.id.raw)

        case .addBlock(let canvasID, let kind, let frame, let title, let text, let source):
            guard let canvas = state.canvases[canvasID] else { throw CommandError.canvasNotFound(canvasID) }
            let existing = state.blocks(in: canvasID).count
            guard existing < CanvasDefaults.blockLimit else {
                throw CommandError.blockLimitReached(limit: CanvasDefaults.blockLimit)
            }

            let blockID = BlockID()
            guard frame.meetsMinimumSize else { throw CommandError.frameTooSmall(blockID) }
            guard frame.isInside(canvasSize: canvas.size) else { throw CommandError.frameOutsideCanvas(blockID) }

            var notices: [Notice] = []
            let clamped = Block.clampText(text)
            if clamped.truncated {
                notices.append(.textTruncated(block: blockID, kept: clamped.kept))
            }
            let block = Block(
                id: blockID,
                canvasID: canvasID,
                kind: kind,
                frame: frame,
                title: title.map { String($0.prefix(200)) },
                text: clamped.text,
                sourceID: source?.id,
                z: existing
            )
            return Plan(canvasID: canvasID, ops: [.blockAdd(block, source)], notices: notices, newID: blockID.raw)

        case .renameBlockTitle(let id, let title):
            guard let block = state.blocks[id] else { throw CommandError.blockNotFound(id) }
            let clamped = title.map { String($0.prefix(200)) }
            return Plan(canvasID: block.canvasID, ops: [.blockTitle(id, clamped)], newID: nil)

        case .updateBlockText(let id, let text):
            guard let block = state.blocks[id] else { throw CommandError.blockNotFound(id) }
            let clamped = Block.clampText(text)
            var notices: [Notice] = []
            if clamped.truncated {
                notices.append(.textTruncated(block: id, kept: clamped.kept))
            }
            return Plan(canvasID: block.canvasID, ops: [.blockText(id, clamped.text)], notices: notices, newID: nil)

        case .setFrames(let updates):
            guard let first = updates.first else { throw CommandError.emptySelection }
            guard let firstBlock = state.blocks[first.id] else { throw CommandError.blockNotFound(first.id) }
            let canvasID = firstBlock.canvasID
            guard let canvas = state.canvases[canvasID] else { throw CommandError.canvasNotFound(canvasID) }
            for update in updates {
                guard let block = state.blocks[update.id] else { throw CommandError.blockNotFound(update.id) }
                guard block.canvasID == canvasID else { throw CommandError.blocksFromDifferentCanvas }
                guard update.frame.meetsMinimumSize else { throw CommandError.frameTooSmall(update.id) }
                guard update.frame.isInside(canvasSize: canvas.size) else {
                    throw CommandError.frameOutsideCanvas(update.id)
                }
            }
            return Plan(canvasID: canvasID, ops: [.blockFrames(updates)], newID: nil)

        case .deleteBlocks(let ids):
            guard let firstID = ids.first else { throw CommandError.emptySelection }
            guard let firstBlock = state.blocks[firstID] else { throw CommandError.blockNotFound(firstID) }
            let canvasID = firstBlock.canvasID
            var ops: [EventOp] = []
            // 删分组 = 子块解组（P1 §7.3：不连带删子块）
            for id in ids {
                guard let block = state.blocks[id] else { throw CommandError.blockNotFound(id) }
                if block.kind == .group {
                    let children = state.blocks.values.filter { $0.groupID == id }.map(\.id)
                    if !children.isEmpty {
                        ops.append(.blockGroup(ids: children, group: nil))
                    }
                }
            }
            ops.append(.blockDelete(ids))
            return Plan(canvasID: canvasID, ops: ops, newID: nil)

        case .groupBlocks(let ids):
            guard let firstID = ids.first else { throw CommandError.emptySelection }
            guard let firstBlock = state.blocks[firstID] else { throw CommandError.blockNotFound(firstID) }
            let canvasID = firstBlock.canvasID
            guard let canvas = state.canvases[canvasID] else { throw CommandError.canvasNotFound(canvasID) }
            guard state.blocks(in: canvasID).count < CanvasDefaults.blockLimit else {
                throw CommandError.blockLimitReached(limit: CanvasDefaults.blockLimit)
            }
            var union: CGRect = .null
            for id in ids {
                guard let block = state.blocks[id] else { throw CommandError.blockNotFound(id) }
                guard block.canvasID == canvasID else { throw CommandError.blocksFromDifferentCanvas }
                union = union.union(block.frame.cgRect)
            }
            // 外扩 16pt 让分组块罩住子块；再夹进画布（宁可贴边，也不能建出越界的块）
            let padded = union.insetBy(dx: -16, dy: -16)
            let groupFrame = Frame(padded).clamped(to: canvas.size)
            let group = Block(
                canvasID: canvasID,
                kind: .group,
                frame: groupFrame,
                title: nil,
                text: "",
                z: -1  // 分组块垫底，别挡住子块
            )
            return Plan(
                canvasID: canvasID,
                ops: [.blockAdd(group, nil), .blockGroup(ids: ids, group: group.id)],
                newID: group.id.raw
            )

        case .setGroup(let ids, let groupID):
            guard let firstID = ids.first else { throw CommandError.emptySelection }
            guard let firstBlock = state.blocks[firstID] else { throw CommandError.blockNotFound(firstID) }
            let canvasID = firstBlock.canvasID
            for id in ids {
                guard let block = state.blocks[id] else { throw CommandError.blockNotFound(id) }
                guard block.canvasID == canvasID else { throw CommandError.blocksFromDifferentCanvas }
                guard block.id != groupID else { throw CommandError.groupTargetInvalid(id) }
            }
            if let groupID {
                guard let group = state.blocks[groupID], group.kind == .group, group.canvasID == canvasID else {
                    throw CommandError.groupTargetInvalid(groupID)
                }
            }
            return Plan(canvasID: canvasID, ops: [.blockGroup(ids: ids, group: groupID)], newID: nil)

        case .addRelation(let from, let to, let label, let bidirectional):
            guard let fromBlock = state.blocks[from] else { throw CommandError.blockNotFound(from) }
            guard let toBlock = state.blocks[to] else { throw CommandError.blockNotFound(to) }
            guard from != to else { throw CommandError.relationSameBlock }
            guard fromBlock.canvasID == toBlock.canvasID else { throw CommandError.relationCrossCanvas }
            let duplicate = state.relations(in: fromBlock.canvasID).contains {
                $0.from == from && $0.to == to && $0.label == label
            }
            guard !duplicate else { throw CommandError.relationDuplicate(label) }
            let relation = Relation(
                canvasID: fromBlock.canvasID,
                from: from,
                to: to,
                label: label,
                bidirectional: bidirectional
            )
            return Plan(canvasID: fromBlock.canvasID, ops: [.relationAdd(relation)], newID: relation.id.raw)

        case .deleteRelation(let id):
            guard let relation = state.relations[id] else { throw CommandError.relationNotFound(id) }
            return Plan(canvasID: relation.canvasID, ops: [.relationDelete(id)], newID: nil)

        case .setCanvasTags(let canvasID, let names):
            guard state.canvases[canvasID] != nil else { throw CommandError.canvasNotFound(canvasID) }
            var ops: [EventOp] = []
            var tagIDs: [TagID] = []
            var seen = Set<String>()
            for rawName in names {
                let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !name.isEmpty, !seen.contains(name) else { continue }
                seen.insert(name)
                if let existing = state.tag(named: name) {
                    tagIDs.append(existing.id)
                } else {
                    let tag = Tag(name: name)
                    ops.append(.tagCreate(tag))
                    tagIDs.append(tag.id)
                }
            }
            ops.append(.tagsSet(canvasID, tagIDs))
            return Plan(canvasID: canvasID, ops: ops, newID: nil)
        }
    }
}
