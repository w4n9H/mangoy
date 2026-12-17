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
    /// 每张画布一条事件流（内存镜像）。真相在 `EventLog` 的 JSONL 里，这里只是为撤销/重放留在手边。
    public private(set) var journal: [CanvasID: [Event]] = [:]

    /// 启动时的一致性检查结果，UI 要挑 `recoveredFromProjection` 这类说出来。
    public private(set) var bootIssues: [BootstrapIssue] = []
    /// 最后一次落盘失败的原因。**不吞**：写盘失败只记下来，内存里的编辑照常进行，
    /// 下次启动会靠 `last_seq` 落后自动补——但用户有权知道。
    public private(set) var lastPersistenceError: String?

    private var log: EventLog?
    /// 投影句柄：写入口只在 CanvasStore 内；`SearchIndex` 的召回/搜索扩展跨文件只读它。
    private(set) var projection: Projection?

    private var undoneChanges: [CanvasID: Set<UUID>] = [:]
    private var undoStacks: [CanvasID: [UUID]] = [:]
    private var redoStacks: [CanvasID: [UUID]] = [:]
    /// P3 §4.2：画布级稳定别名（由事件流派生，块号只增不减）
    private var aliasBooks: [CanvasID: CanvasAliasBook] = [:]

    /// nonisolated：构造不碰任何隔离状态，但**默认参数是在非隔离上下文求值的**，
    /// 不标这个的话 `WorkspaceModel(store: CanvasStore())` 的默认值会编不过。
    /// 无参构造 = 纯内存（测试与演示用），不落盘。
    nonisolated public init() {}

    // MARK: - 启动

    /// 打开持久化存储并把磁盘上的状态装回来。
    public static func open(_ config: PersistenceConfig = .standard) throws -> CanvasStore {
        let store = CanvasStore()
        let log = EventLog(root: config.logRoot)
        let projection = try Projection(databaseURL: config.databaseURL)
        store.log = log
        store.projection = projection
        try store.restore(log: log, projection: projection)
        return store
    }

    /// 启动一致性检查（P1 §6 四条路径）。判断顺序就是文档顺序，别重排——
    /// "JSONL 有、库没有" 与 "库有、JSONL 没有" 必须走完全相反的两条路。
    private func restore(log: EventLog, projection: Projection) throws {
        let now = Date()
        let logIDs = Set(try log.canvasIDs())
        let dbIDs = Set(try projection.knownCanvases())
        let dbState = try projection.loadState()
        var loaded = CanvasState()
        var usedJournalReplay = false

        for canvasID in logIDs.union(dbIDs) {
            let read = try log.read(canvasID)
            if read.skippedLines > 0 {
                bootIssues.append(.skippedCorruptLines(canvasID, count: read.skippedLines))
            }

            if read.events.isEmpty {
                guard dbIDs.contains(canvasID) else { continue }
                // 路径 4：事件流没了，库还在 → 反推一份事件流写回去，并明说
                let events = JournalRecovery.synthesize(state: dbState, canvas: canvasID, now: now)
                guard !events.isEmpty else { continue }
                try log.append(events, canvas: canvasID)
                journal[canvasID] = events
                aliasBooks[canvasID] = CanvasAliasBook(events: events)
                Self.replay(events, canvas: canvasID, into: &loaded, skipping: [])
                try projection.rebuild(canvasID, from: events, skipping: [])
                undoStacks[canvasID] = Self.undoStack(in: events)
                bootIssues.append(.recoveredFromProjection(canvasID))
                usedJournalReplay = true
                continue
            }

            journal[canvasID] = read.events
            aliasBooks[canvasID] = CanvasAliasBook(events: read.events)
            let skipped = Self.undoneChangeSets(in: read.events)
            undoStacks[canvasID] = Self.undoStack(in: read.events)

            let dbSeq = dbIDs.contains(canvasID) ? (dbState.lastSeqByCanvas[canvasID] ?? 0) : -1
            if dbSeq == read.lastSeq {
                // 路径 1：投影正好，直接拿它（不折叠事件）
                Self.mergeFromProjection(dbState, canvas: canvasID, into: &loaded)
                undoneChanges[canvasID] = skipped
            } else {
                // 路径 2/3（以及"库比事件流新"这种手改数据目录的情形）：一律以事件流为准重建
                Self.replay(read.events, canvas: canvasID, into: &loaded, skipping: skipped)
                undoneChanges[canvasID] = skipped
                try projection.rebuild(canvasID, from: read.events, skipping: skipped)
                usedJournalReplay = true
                if dbSeq < 0 {
                    bootIssues.append(.replayedAll(canvasID))
                } else if dbSeq < read.lastSeq {
                    bootIssues.append(.replayedDelta(canvasID, from: dbSeq, to: read.lastSeq))
                }
            }
        }

        // 全局标签事件（重命名/合并）跨画布：只要有画布走了事件流重放，就必须整库按统一顺序重放，
        // 否则逐画布重放会把别的画布上旧的 tagsSet 盖回合并前状态
        let hasGlobalTagOps = journal.values.contains { events in
            events.contains { $0.op.isGlobalTagOp }
        }
        if usedJournalReplay && hasGlobalTagOps {
            state = loaded
            rebuildAll()
            loaded = state
            do {
                try projection.rebuildAll(journal, skipping: undoneChanges)
            } catch {
                lastPersistenceError = "重建标签投影失败：\(error)"
            }
        }
        loaded.pruneDanglingCanvasLinks()
        loaded.pruneUnreferencedTags()
        state = loaded
    }

    private static func mergeFromProjection(_ source: CanvasState, canvas id: CanvasID, into state: inout CanvasState) {
        if let canvas = source.canvases[id] { state.canvases[id] = canvas }
        for block in source.blocks.values where block.canvasID == id { state.blocks[block.id] = block }
        for relation in source.relations.values where relation.canvasID == id { state.relations[relation.id] = relation }
        // 投影里的标签表只留仍被引用的行（与内存同口径），全量带过来即可
        for tag in source.tags.values { state.tags[tag.id] = tag }
        // Source 没有 canvasID，只能全量带过来（它本来也是被块引用的）
        for item in source.sources.values { state.sources[item.id] = item }
        // 跨画布关联也是全局表：每张画布合并时都全量带过来（字典幂等）
        for link in source.canvasLinks.values { state.canvasLinks[link.id] = link }
        state.tagsByCanvas[id] = source.tagsByCanvas[id] ?? []
        state.lastSeqByCanvas[id] = source.lastSeqByCanvas[id]
    }

    private static func replay(_ events: [Event], canvas id: CanvasID, into state: inout CanvasState, skipping: Set<UUID>) {
        for event in events where !skipping.contains(event.cs) || event.op.isTagCreate {
            state.apply(event)
        }
        state.lastSeqByCanvas[id] = events.last?.seq ?? 0
    }

    /// 被撤销且未被重做的 ChangeSet。撤销是永久跳过（与内存里的 `undoneChanges` 同语义）。
    private static func undoneChangeSets(in events: [Event]) -> Set<UUID> {
        var undone: Set<UUID> = []
        for event in events {
            switch event.op {
            case .undo(let target): undone.insert(target)
            case .redo(let target): undone.remove(target)
            default: break
            }
        }
        return undone
    }

    /// 重启后还能继续撤销：按事件顺序重演栈。
    /// 重做栈故意不重建——多天之后的重做没有意义，留着只会误触（P1 §5.4）。
    private static func undoStack(in events: [Event]) -> [UUID] {
        var stack: [UUID] = []
        var seen: Set<UUID> = []
        for event in events {
            switch event.op {
            case .undo(let target):
                stack.removeAll { $0 == target }
            case .redo(let target):
                if !stack.contains(target) { stack.append(target) }
            default:
                if !seen.contains(event.cs) {
                    seen.insert(event.cs)
                    stack.append(event.cs)
                }
            }
        }
        return Array(stack.suffix(CanvasDefaults.undoDepth))
    }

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
    /// P4 §4.2：全部跨画布显式关联（Graph 与摘要卡用；端点已删的脏数据由读取方按现存画布过滤）
    public func canvasLinks() -> [CanvasLink] {
        state.canvasLinks.values.sorted {
            ($0.createdAt, $0.id.raw.uuidString) < ($1.createdAt, $1.id.raw.uuidString)
        }
    }
    public func tags(of canvasID: CanvasID) -> [Tag] { state.tags(of: canvasID) }
    public func events(of canvasID: CanvasID) -> [Event] { journal[canvasID] ?? [] }
    public func canUndo(_ canvasID: CanvasID) -> Bool { !(undoStacks[canvasID] ?? []).isEmpty }
    public func canRedo(_ canvasID: CanvasID) -> Bool { !(redoStacks[canvasID] ?? []).isEmpty }

    // MARK: - 撤销可见化（P3 §5：右栏「撤销本轮 / 已撤销」只读这里）

    /// 撤销栈顶的 ChangeSet（= 下一次 ⌘Z 会撤的那条）
    public func topUndoChangeSet(_ canvasID: CanvasID) -> UUID? { undoStacks[canvasID]?.last }
    /// 重做栈顶的 ChangeSet（= 下一次 ⌘⇧Z 会恢复的那条）
    public func topRedoChangeSet(_ canvasID: CanvasID) -> UUID? { redoStacks[canvasID]?.last }
    /// 这条 ChangeSet 现在是否处于"已撤销"状态（重启后也从事件流折回来）
    public func isUndone(_ changeSet: UUID, canvasID: CanvasID) -> Bool {
        undoneChanges[canvasID]?.contains(changeSet) ?? false
    }
    /// 这条 ChangeSet 能不能整组撤销：**只有它在撤销栈顶**才行（线性历史，不跳撤）
    public func isUndoable(_ changeSet: UUID, canvasID: CanvasID) -> Bool {
        undoStacks[canvasID]?.last == changeSet
    }

    // MARK: - 全文检索（P4 §4.1：UI 只走这里，索引算投影派生）

    /// 启动/进入搜索面时调一次：版本不符自动重建；表缺失/损坏只返回 `.broken` 不挡启动。
    @discardableResult
    public func prepareSearch() -> SearchStatus {
        guard let projection else { return .broken("未打开持久化存储，全文索引不可用") }
        return (try? SearchIndex.prepare(projection: projection)) ?? .broken("全文索引不可用")
    }

    /// 用户点「重建索引」：丢表重灌并重新探测
    @discardableResult
    public func rebuildSearch() -> SearchStatus {
        guard let projection else { return .broken("未打开持久化存储，全文索引不可用") }
        do {
            try SearchIndex.rebuild(projection: projection)
            return try SearchIndex.prepare(projection: projection)
        } catch {
            return .broken("重建索引失败：\(error)")
        }
    }

    public func search(_ query: String, scope: SearchScope = SearchScope(), limit: Int = 50) -> [BlockHit] {
        guard let projection else { return [] }
        return SearchIndex.search(query, scope: scope, limit: limit, in: projection)
    }

    public func searchCount(_ query: String, scope: SearchScope = SearchScope()) -> Int {
        guard let projection else { return 0 }
        return SearchIndex.count(query, scope: scope, in: projection)
    }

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
        observeAliases(changeSet.events, canvas: plan.canvasID)
        for event in changeSet.events {
            state.apply(event)
        }
        state.pruneUnreferencedTags()
        state.lastSeqByCanvas[plan.canvasID] = seq - 1
        // ⚠️ 不清 undoneChanges：被撤销过的 ChangeSet 永久跳过，否则之后再 undo 触发的 rebuild
        // 会把它们又折回来（撤销过的内容诈尸）。重做栈清空就够了。
        redoStacks[plan.canvasID] = []
        pushUndo(changeSet.id, for: plan.canvasID)
        persist(changeSet)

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

    /// 按 ChangeSet 整组撤销（P2a：编辑 loop 失败要「撤掉本轮」）。
    ///
    /// **只在它是撤销栈顶时生效**：栈中间或栈底的一律不撤 —— 否则会把用户之前的一步
    /// 一起撤错，比"少撤一次"糟得多。不是栈顶就返回 nil，调用方据此决定怎么说。
    @discardableResult
    public func undo(target changeSet: UUID, canvasID: CanvasID, now: Date = Date()) throws -> ApplyResult? {
        guard var stack = undoStacks[canvasID], stack.last == changeSet else { return nil }
        stack.removeLast()
        undoStacks[canvasID] = stack
        redoStacks[canvasID, default: []].append(changeSet)
        undoneChanges[canvasID, default: []].insert(changeSet)
        return try appendBookkeeping(op: .undo(changeSet), canvasID: canvasID, now: now)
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

    // MARK: - 一轮一条 ChangeSet（P2 §5.2）

    /// 一次「Agent 回合」= **一条 ChangeSet**：`createCanvas` + `addBlock`×n + `addRelation`×m + `setFrames`
    /// 共用一个 `cs` id，用户按一次 ⌘Z 就撤干净。
    ///
    /// 为什么不做成 n 次 `apply`：撤销粒度就是 ChangeSet，n 条 = 要撤 n 次（§5.2 的取舍表）。
    /// 为什么不加新事件类型：`build` 里只放 P1 已有的命令，产出的还是同样的 `EventOp`，
    /// 只是共用 `cs` —— 没多一条写路径，重放/投影代码零改动。
    /// 失败语义：任何一步抛错就 `rebuild` 回去（此时还没写盘，重建即回滚），画布零残留。
    public func applyTurn(
        origin: Origin = .human,
        intent: String? = nil,
        now: Date = Date(),
        _ build: (TurnBuilder) throws -> Void
    ) throws -> ApplyResult {
        let builder = TurnBuilder(store: self, origin: origin, intent: intent, now: now)
        do {
            try build(builder)
            return try finish(builder)
        } catch {
            rollback(builder)
            throw error
        }
    }

    /// 把一条命令折进当前回合：校验照走 `makePlan`，ops **立刻折进 state**（后面的命令才看得到
    /// 前面刚建的块），但事件先攒着 —— 一次落盘、一个 `cs`。
    fileprivate func step(_ command: CanvasCommand, in builder: TurnBuilder, now: Date) throws -> Plan {
        let plan = try makePlan(command, now: now)
        if let existing = builder.canvasID, existing != plan.canvasID {
            // 一轮只写一张画布：跨画布的事件没法共用一个 ChangeSet
            throw CommandError.blocksFromDifferentCanvas
        }
        builder.canvasID = plan.canvasID
        builder.notices += plan.notices
        if builder.firstNewID == nil { builder.firstNewID = plan.newID }
        builder.touched.insert(plan.canvasID)

        var seq = builder.seq ?? nextSeq(for: plan.canvasID)
        for op in plan.ops {
            let event = Event(seq: seq, ts: now, cs: builder.changeSetID, origin: builder.origin, op: op)
            builder.events.append(event)
            state.apply(event)
            seq += 1
        }
        state.pruneUnreferencedTags()
        builder.seq = seq
        state.lastSeqByCanvas[plan.canvasID] = seq - 1
        return plan
    }

    /// 第二趟（量高后的 `setFrames`）**追加进同一个 ChangeSet**：不新增撤销条目。
    ///
    /// §3.4 要的是"两次落块都在同一个 ChangeSet 里，用户只看到一次撤销"，而量高必须在块视图
    /// 出现之后才做得到 —— 同一次同步调用里完成不了，只能分两次写、共用一个 `cs`。
    /// 这一轮若已被撤销，直接不写（否则撤销过的内容会诈尸）。
    @discardableResult
    public func continueTurn(
        _ changeSetID: UUID,
        canvasID: CanvasID,
        origin: Origin = .human,
        intent: String? = nil,
        now: Date = Date(),
        _ build: (TurnBuilder) throws -> Void
    ) throws -> ApplyResult? {
        if undoneChanges[canvasID]?.contains(changeSetID) == true { return nil }
        let builder = TurnBuilder(store: self, origin: origin, intent: intent, now: now,
                                  changeSetID: changeSetID, canvasID: canvasID, pushesUndo: false)
        do {
            try build(builder)
            return try finish(builder)
        } catch {
            rollback(builder)
            throw error
        }
    }

    fileprivate func finish(_ builder: TurnBuilder) throws -> ApplyResult {
        guard let canvasID = builder.canvasID, !builder.events.isEmpty else {
            throw CommandError.emptySelection
        }
        let changeSet = ChangeSet(id: builder.changeSetID,
                                  canvasID: canvasID,
                                  origin: builder.origin,
                                  intent: builder.intent,
                                  ts: builder.now,
                                  events: builder.events)
        journal[canvasID, default: []].append(contentsOf: builder.events)
        observeAliases(builder.events, canvas: canvasID)
        // 与单条 apply 同样的收尾：重做栈清空、撤销栈入一条、落盘一次
        redoStacks[canvasID] = []
        if builder.pushesUndo {
            pushUndo(changeSet.id, for: canvasID)
        }
        persist(changeSet)
        return ApplyResult(changeSet: changeSet, newID: builder.firstNewID, notices: builder.notices)
    }

    fileprivate func rollback(_ builder: TurnBuilder) {
        for canvasID in builder.touched { rebuild(canvasID) }
    }

    // MARK: - 内部

    /// fileprivate：`applyTurn` 的构建器要能拿到 plan 的 newID / notices（同文件内）
    fileprivate struct Plan {
        fileprivate var canvasID: CanvasID
        fileprivate var ops: [EventOp]
        fileprivate var notices: [Notice] = []
        fileprivate var newID: UUID?
    }

    private func nextSeq(for canvasID: CanvasID) -> Int {
        (journal[canvasID]?.last?.seq ?? 0) + 1
    }

    /// 新写入的事件里若有 blockAdd，就把新块号收进画布级别名表（P3 §4.2）
    private func observeAliases(_ events: [Event], canvas canvasID: CanvasID) {
        var book = aliasBooks[canvasID] ?? CanvasAliasBook()
        book.ingest(events)
        aliasBooks[canvasID] = book
    }

    /// 画布级稳定别名表（只读快照；loop 每轮从这里同步 `CanvasAliasTable`）
    public func aliasBook(_ canvasID: CanvasID) -> CanvasAliasBook {
        aliasBooks[canvasID] ?? CanvasAliasBook()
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
        if let target = op.bookkeepingTarget, isGlobalTagChange(target, canvasID: canvasID) {
            rebuildAll()
        } else {
            rebuild(canvasID)
        }
        // 撤销/重做没有新内容，但事件必须落盘——否则"撤销后重启"结果不一致
        persist(changeSet)
        return ApplyResult(changeSet: changeSet, newID: nil, notices: [])
    }

    // MARK: - 落盘

    /// 先写事件流（真相），再写投影（可重建）。顺序不能反：
    /// 投影写失败顶多下次启动补差额；事件流写失败而投影成功了，就是"库里有的内容真相里没有"。
    private func persist(_ changeSet: ChangeSet) {
        guard let log, let projection else { return }
        let canvasID = changeSet.canvasID

        // 硬删画布：事件流和投影行一起清掉。留着文件的话下次启动会把它重放回来。
        if changeSet.events.contains(where: { if case .canvasDelete = $0.op { return true } else { return false } }) {
            do {
                try log.remove(canvasID)
                try projection.forget(canvasID)
                journal[canvasID] = nil
                undoneChanges[canvasID] = nil
                undoStacks[canvasID] = nil
                redoStacks[canvasID] = nil
                aliasBooks[canvasID] = nil
            } catch {
                lastPersistenceError = "删除画布文件失败：\(error)"
            }
            return
        }

        do {
            try log.append(changeSet.events, canvas: canvasID)
        } catch {
            lastPersistenceError = "写事件流失败：\(error)"
            return
        }

        do {
            let isBookkeeping = changeSet.events.allSatisfy {
                if case .undo = $0.op { return true }
                if case .redo = $0.op { return true }
                return false
            }
            if isBookkeeping {
                // 撤销/重做改了"跳过哪些 ChangeSet"，增量 upsert 表达不了 → 整画布重建；
                // 全局标签变更影响所有画布的标签引用 → 整库重建
                let target = changeSet.events.lazy.compactMap { $0.op.bookkeepingTarget }.first
                if let target, isGlobalTagChange(target, canvasID: canvasID) {
                    try projection.rebuildAll(journal, skipping: undoneChanges)
                } else {
                    try projection.rebuild(
                        canvasID,
                        from: journal[canvasID] ?? [],
                        skipping: undoneChanges[canvasID] ?? []
                    )
                }
            } else {
                try projection.apply(changeSet.events, canvas: canvasID)
            }
            lastPersistenceError = nil
        } catch {
            lastPersistenceError = "更新索引失败（重启会从事件流补回）：\(error)"
        }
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
        // 本画布流里记的跨画布关联（from == 本画布）跟着重放；别家指向本画布的归别家流
        for linkID in state.canvasLinks.filter({ $0.value.from == canvasID }).map(\.key) {
            state.canvasLinks.removeValue(forKey: linkID)
        }
        state.tagsByCanvas[canvasID] = nil
        state.lastSeqByCanvas[canvasID] = nil

        let skipped = undoneChanges[canvasID] ?? []
        let events = journal[canvasID] ?? []
        for event in events where !skipped.contains(event.cs) || event.op.isTagCreate {
            state.apply(event)
        }
        state.pruneUnreferencedTags()
        state.lastSeqByCanvas[canvasID] = events.last?.seq ?? 0
    }

    /// 整库重放（全局标签变更被撤销/重做时）：基础事件按流重放，全局标签事件统一放最后按时间顺序。
    private func rebuildAll() {
        var fresh = CanvasState()
        for (_, event) in allActiveEvents() {
            fresh.apply(event)
        }
        for id in journal.keys {
            fresh.lastSeqByCanvas[id] = journal[id]?.last?.seq ?? 0
        }
        fresh.pruneDanglingCanvasLinks()
        fresh.pruneUnreferencedTags()
        state = fresh
    }

    private func allActiveEvents() -> [(CanvasID, Event)] {
        let ids = journal.keys.sorted { $0.raw.uuidString < $1.raw.uuidString }
        var base: [(CanvasID, Event)] = []
        var global: [(CanvasID, Event)] = []
        for id in ids {
            let skipped = undoneChanges[id] ?? []
            for event in journal[id] ?? [] where !event.op.isBookkeeping && (!skipped.contains(event.cs) || event.op.isTagCreate) {
                if event.op.isGlobalTagOp {
                    global.append((id, event))
                } else {
                    base.append((id, event))
                }
            }
        }
        global.sort { lhs, rhs in
            if lhs.1.ts != rhs.1.ts { return lhs.1.ts < rhs.1.ts }
            let l = lhs.0.raw.uuidString, r = rhs.0.raw.uuidString
            if l != r { return l < r }
            return lhs.1.seq < rhs.1.seq
        }
        return base + global
    }

    private func isGlobalTagChange(_ target: UUID, canvasID: CanvasID) -> Bool {
        (journal[canvasID] ?? []).contains { $0.cs == target && $0.op.isGlobalTagOp }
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

        case .setBlockStyle(let id, let style):
            guard let block = state.blocks[id] else { throw CommandError.blockNotFound(id) }
            return Plan(canvasID: block.canvasID, ops: [.blockStyle(id, style)], newID: nil)

        case .setZ(let updates):
            guard let first = updates.first else { throw CommandError.emptySelection }
            guard let firstBlock = state.blocks[first.id] else { throw CommandError.blockNotFound(first.id) }
            let canvasID = firstBlock.canvasID
            for update in updates {
                guard let block = state.blocks[update.id] else { throw CommandError.blockNotFound(update.id) }
                guard block.canvasID == canvasID else { throw CommandError.blocksFromDifferentCanvas }
            }
            return Plan(canvasID: canvasID, ops: [.blockZ(updates)], newID: nil)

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

        case .linkCanvases(let from, let to, let label, let bidirectional):
            guard let fromCanvas = state.canvases[from] else { throw CommandError.canvasNotFound(from) }
            guard let toCanvas = state.canvases[to] else { throw CommandError.canvasNotFound(to) }
            guard from != to else { throw CommandError.canvasLinkSameCanvas }
            if fromCanvas.archived { throw CommandError.canvasLinkArchived(from) }
            if toCanvas.archived { throw CommandError.canvasLinkArchived(to) }
            // 同一对画布同语义只留一条（不分方向与哪端为 from）
            let duplicate = state.canvasLinks.values.contains { link in
                link.label == label
                    && ((link.from == from && link.to == to) || (link.from == to && link.to == from))
            }
            guard !duplicate else { throw CommandError.canvasLinkDuplicate(label) }
            let link = CanvasLink(from: from, to: to, label: label, bidirectional: bidirectional, createdAt: now)
            return Plan(canvasID: from, ops: [.canvasLink(link)], newID: link.id.raw)

        case .unlinkCanvases(let id):
            guard let link = state.canvasLinks[id] else { throw CommandError.canvasLinkNotFound(id) }
            return Plan(canvasID: link.from, ops: [.canvasUnlink(id)], newID: nil)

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

        case .renameTag(let id, let name):
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { throw CommandError.emptyTagName }
            guard state.tags[id] != nil else { throw CommandError.tagNotFound(id) }
            if let existing = state.tag(named: trimmed), existing.id != id {
                throw CommandError.duplicateTagName(trimmed)
            }
            let owner = try tagOwnerStream(id)
            return Plan(canvasID: owner, ops: [.tagRename(id, trimmed)], newID: nil)

        case .mergeTags(let from, let into):
            guard from != into else { throw CommandError.tagNotFound(from) }
            guard state.tags[from] != nil else { throw CommandError.tagNotFound(from) }
            guard state.tags[into] != nil else { throw CommandError.tagNotFound(into) }
            let owner = try tagOwnerStream(from, fallback: into)
            return Plan(canvasID: owner, ops: [.tagMerge(from: from, to: into)], newID: nil)
        }
    }

    /// 全局标签事件记在哪个画布的事件流里：优先首个使用该标签的画布（按 id 确定），
    /// 没有使用方就退到 fallback 标签的使用方，再退到首张画布。撤销/重做也从这条流走。
    private func tagOwnerStream(_ tagID: TagID, fallback: TagID? = nil) throws -> CanvasID {
        let ordered = state.canvases.keys.sorted { $0.raw.uuidString < $1.raw.uuidString }
        if let using = ordered.first(where: { state.tagsByCanvas[$0]?.contains(tagID) == true }) {
            return using
        }
        if let fallback,
           let usingFallback = ordered.first(where: { state.tagsByCanvas[$0]?.contains(fallback) == true }) {
            return usingFallback
        }
        if let first = ordered.first { return first }
        throw CommandError.tagNotFound(tagID)
    }
}

// MARK: - 回合构建器

/// `applyTurn` 里拿到的构建器：每个方法就是一条 P1 已有命令，**共用一个 ChangeSet**。
///
/// 为什么要它：`addRelation` 需要 `BlockID`，而 `addBlock` 的 ID 是 store 分配的 ——
/// 不在同一次调用里拿，就只能先建块再建关系，那是两条 ChangeSet（撤两次）。
@MainActor
public final class TurnBuilder {
    fileprivate let changeSetID: UUID
    fileprivate let origin: Origin
    fileprivate let intent: String?
    fileprivate let now: Date
    fileprivate let pushesUndo: Bool

    fileprivate var canvasID: CanvasID?
    fileprivate var events: [Event] = []
    fileprivate var notices: [Notice] = []
    fileprivate var firstNewID: UUID?
    fileprivate var seq: Int?
    fileprivate var touched: Set<CanvasID> = []

    private unowned let store: CanvasStore

    fileprivate init(store: CanvasStore, origin: Origin, intent: String?, now: Date,
                     changeSetID: UUID = UUID(), canvasID: CanvasID? = nil, pushesUndo: Bool = true) {
        self.store = store
        self.origin = origin
        self.intent = intent
        self.now = now
        self.changeSetID = changeSetID
        self.canvasID = canvasID
        self.pushesUndo = pushesUndo
    }

    /// 本轮要写的画布（第一条命令定下来，后面必须一致）。
    public var canvas: CanvasID? { canvasID }

    @discardableResult
    public func createCanvas(title: String, size: Size) throws -> CanvasID {
        let plan = try store.step(.createCanvas(title: title, size: size), in: self, now: now)
        guard let raw = plan.newID else { throw CommandError.canvasNotFound(CanvasID()) }
        return CanvasID(raw: raw)
    }

    @discardableResult
    public func addBlock(canvas: CanvasID? = nil,
                         kind: BlockKind,
                         frame: Frame,
                         title: String? = nil,
                         text: String,
                         source: Source? = nil) throws -> BlockID {
        guard let canvasID = canvas ?? self.canvasID else { throw CommandError.emptySelection }
        let plan = try store.step(.addBlock(canvas: canvasID, kind: kind, frame: frame,
                                            title: title, text: text, source: source),
                                  in: self, now: now)
        guard let raw = plan.newID else { throw CommandError.blockNotFound(BlockID()) }
        return BlockID(raw: raw)
    }

    public func setStyle(_ style: BlockStyle, for block: BlockID) throws {
        _ = try store.step(.setBlockStyle(block, style), in: self, now: now)
    }

    /// P2a：改正文（`update_text`）
    public func updateText(_ text: String, for block: BlockID) throws {
        _ = try store.step(.updateBlockText(block, text), in: self, now: now)
    }

    /// P2a：改标题（`rename_block`，`nil` = 清空）
    public func renameTitle(_ title: String?, for block: BlockID) throws {
        _ = try store.step(.renameBlockTitle(block, title), in: self, now: now)
    }

    /// P2a：删块（`delete_block`）
    public func deleteBlocks(_ blocks: [BlockID]) throws {
        _ = try store.step(.deleteBlocks(blocks), in: self, now: now)
    }

    /// P2a：删关系（`remove_relation`）
    public func removeRelation(_ id: RelationID) throws {
        _ = try store.step(.deleteRelation(id), in: self, now: now)
    }

    public func addRelation(from: BlockID, to: BlockID,
                            label: RelationLabel, bidirectional: Bool = false) throws {
        _ = try store.step(.addRelation(from: from, to: to, label: label, bidirectional: bidirectional),
                           in: self, now: now)
    }

    /// 第二趟量高后**一次**写回全部 frame（§3.4 第 3 条：一次 setFrames 就是一步撤销）。
    public func setFrames(_ updates: [FrameUpdate]) throws {
        guard !updates.isEmpty else { return }
        _ = try store.step(.setFrames(updates), in: self, now: now)
    }

    public func setTags(_ names: [String]) throws {
        guard let canvasID = self.canvasID else { throw CommandError.emptySelection }
        _ = try store.step(.setCanvasTags(canvasID, names), in: self, now: now)
    }

    /// 把本回合绑到一张**已存在**的画布并改标题（如刚 ⌘N 的空画布）：
    /// 第一条 `renameCanvas` 同时把 `TurnBuilder.canvasID` 定到这张，后面的 `addBlock` / `setTags` 才落得进来。
    public func useCanvas(_ canvas: CanvasID, title: String) throws {
        _ = try store.step(.renameCanvas(canvas, title), in: self, now: now)
    }

    public func rename(_ title: String) throws {
        guard let canvasID = self.canvasID else { throw CommandError.emptySelection }
        _ = try store.step(.renameCanvas(canvasID, title), in: self, now: now)
    }
}
