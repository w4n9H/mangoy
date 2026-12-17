import Foundation

enum ProjectionError: Error, CustomStringConvertible {
    case tagNameConflict(name: String)

    var description: String {
        switch self {
        case .tagNameConflict(let name): return "标签名冲突：\(name) 同时指向两个仍被引用的 ID"
        }
    }
}

/// SQLite 投影：**可以随时丢掉重建的派生数据**（真相在 JSONL，D1）。
///
/// 它存在的唯一理由是"启动别每次都重放全部历史"，所以里头的每一行都必须能从事件流再算出来。
/// 所有写操作包在一个事务里：崩在半个事务上，`last_seq` 会谎报进度，后面就再也不会补差额了。
@MainActor
public final class Projection {
    let box: SQLiteBox
    /// P4：全文索引状态。FTS5 不可用 / 表坏了不挡启动，由 `SearchIndex.prepare` 报 `.broken`
    var searchAvailable = false
    var searchFault: String?

    public init(databaseURL: URL) throws {
        try FileManager.default.createDirectory(
            at: databaseURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        box = try SQLiteBox(path: databaseURL.path)
        try migrate()
    }

    private func migrate() throws {
        try box.execute("""
        CREATE TABLE IF NOT EXISTS canvases(
            id TEXT PRIMARY KEY,
            title TEXT NOT NULL,
            w REAL NOT NULL,
            h REAL NOT NULL,
            created_at REAL NOT NULL,
            updated_at REAL NOT NULL,
            archived INTEGER NOT NULL DEFAULT 0,
            last_seq INTEGER NOT NULL DEFAULT 0
        );
        CREATE TABLE IF NOT EXISTS blocks(
            id TEXT PRIMARY KEY,
            canvas_id TEXT NOT NULL,
            kind TEXT NOT NULL,
            x REAL NOT NULL, y REAL NOT NULL, w REAL NOT NULL, h REAL NOT NULL,
            title TEXT,
            text TEXT NOT NULL DEFAULT '',
            source_id TEXT,
            group_id TEXT,
            z INTEGER NOT NULL DEFAULT 0,
            shape TEXT NOT NULL DEFAULT 'card',
            tint TEXT NOT NULL DEFAULT 'plain',
            font_scale TEXT NOT NULL DEFAULT 'medium',
            align TEXT NOT NULL DEFAULT 'leading'
        );
        CREATE TABLE IF NOT EXISTS sources(
            id TEXT PRIMARY KEY,
            kind TEXT NOT NULL,
            title TEXT NOT NULL,
            url TEXT,
            path TEXT,
            captured_at REAL NOT NULL
        );
        CREATE TABLE IF NOT EXISTS relations(
            id TEXT PRIMARY KEY,
            canvas_id TEXT NOT NULL,
            from_id TEXT NOT NULL,
            to_id TEXT NOT NULL,
            label TEXT NOT NULL,
            bidirectional INTEGER NOT NULL DEFAULT 0
        );
        CREATE TABLE IF NOT EXISTS tags(
            id TEXT PRIMARY KEY,
            name TEXT NOT NULL UNIQUE
        );
        CREATE TABLE IF NOT EXISTS canvas_tags(
            canvas_id TEXT NOT NULL,
            tag_id TEXT NOT NULL,
            PRIMARY KEY(canvas_id, tag_id)
        );
        CREATE TABLE IF NOT EXISTS app_state(
            key TEXT PRIMARY KEY,
            value TEXT NOT NULL
        );
        CREATE TABLE IF NOT EXISTS canvas_links(
            id TEXT PRIMARY KEY,
            from_id TEXT NOT NULL,
            to_id TEXT NOT NULL,
            label TEXT NOT NULL,
            bidirectional INTEGER NOT NULL DEFAULT 0,
            created_at REAL NOT NULL
        );
        CREATE INDEX IF NOT EXISTS idx_blocks_canvas ON blocks(canvas_id);
        CREATE INDEX IF NOT EXISTS idx_relations_canvas ON relations(canvas_id);
        CREATE INDEX IF NOT EXISTS idx_canvas_links_from ON canvas_links(from_id);
        CREATE INDEX IF NOT EXISTS idx_canvas_links_to ON canvas_links(to_id);
        """)

        // 老库补列：`CREATE TABLE IF NOT EXISTS` 对已存在的表一个字都不会加。
        // 这几列都是 DEFAULT 兜底，旧行直接取默认值，不需要回填。
        try addColumnIfMissing("blocks", column: "shape", definition: "TEXT NOT NULL DEFAULT 'card'")
        try addColumnIfMissing("blocks", column: "tint", definition: "TEXT NOT NULL DEFAULT 'plain'")
        try addColumnIfMissing("blocks", column: "font_scale", definition: "TEXT NOT NULL DEFAULT 'medium'")
        try addColumnIfMissing("blocks", column: "align", definition: "TEXT NOT NULL DEFAULT 'leading'")

        // P4：全文索引也是投影的一部分（派生数据，随时可丢重建，D1 不变）
        try box.execute("CREATE TABLE IF NOT EXISTS search_meta(key TEXT PRIMARY KEY, value TEXT NOT NULL);")
        searchAvailable = SearchIndex.isAvailable()
        if searchAvailable {
            do {
                try ensureFTSTable()
            } catch {
                searchAvailable = false
                searchFault = "建全文索引表失败：\(error)"
            }
        }
    }

    private func addColumnIfMissing(_ table: String, column: String, definition: String) throws {
        let existing = try box.rows("PRAGMA table_info(\(table));").compactMap { $0.count > 1 ? $0[1].stringValue : nil }
        guard !existing.contains(column) else { return }
        try box.execute("ALTER TABLE \(table) ADD COLUMN \(column) \(definition);")
    }

    // MARK: - 读

    public func lastSeq(_ canvas: CanvasID) throws -> Int {
        Int(try box.scalar("SELECT last_seq FROM canvases WHERE id = ?;", [.text(canvas.raw.uuidString)]).intValue ?? 0)
    }

    public func knownCanvases() throws -> [CanvasID] {
        try box.rows("SELECT id FROM canvases;").compactMap { row in
            row.first?.stringValue.flatMap(UUID.init(uuidString:)).map { CanvasID(raw: $0) }
        }
    }

    public func hasCanvas(_ canvas: CanvasID) throws -> Bool {
        !(try box.rows("SELECT 1 FROM canvases WHERE id = ?;", [.text(canvas.raw.uuidString)])).isEmpty
    }

    /// 从投影整装回内存。**这就是"投影能独立启动"的证明**——它不读事件流。
    public func loadState() throws -> CanvasState {
        var state = CanvasState()

        for row in try box.rows("""
            SELECT id, title, w, h, created_at, updated_at, archived, last_seq FROM canvases;
            """) {
            guard let raw = row[0].stringValue, let uuid = UUID(uuidString: raw) else { continue }
            let id = CanvasID(raw: uuid)
            state.canvases[id] = Canvas(
                id: id,
                title: row[1].stringValue ?? "",
                size: Size(width: row[2].doubleValue ?? 0, height: row[3].doubleValue ?? 0),
                createdAt: Date(timeIntervalSince1970: row[4].doubleValue ?? 0),
                updatedAt: Date(timeIntervalSince1970: row[5].doubleValue ?? 0),
                archived: (row[6].intValue ?? 0) != 0
            )
            state.lastSeqByCanvas[id] = Int(row[7].intValue ?? 0)
        }

        for row in try box.rows("""
            SELECT id, kind, title, url, path, captured_at FROM sources;
            """) {
            guard let raw = row[0].stringValue, let uuid = UUID(uuidString: raw) else { continue }
            let id = SourceID(raw: uuid)
            state.sources[id] = Source(
                id: id,
                kind: row[1].stringValue.flatMap(SourceKind.init(rawValue:)) ?? .manual,
                title: row[2].stringValue ?? "",
                url: row[3].stringValue,
                path: row[4].stringValue,
                capturedAt: Date(timeIntervalSince1970: row[5].doubleValue ?? 0)
            )
        }

        for row in try box.rows("""
            SELECT id, canvas_id, kind, x, y, w, h, title, text, source_id, group_id, z,
                   shape, tint, font_scale, align FROM blocks;
            """) {
            guard let id = makeID(BlockID.self, row[0]), let canvasID = makeID(CanvasID.self, row[1]) else { continue }
            state.blocks[id] = Block(
                id: id,
                canvasID: canvasID,
                kind: row[2].stringValue.flatMap(BlockKind.init(rawValue:)) ?? .text,
                frame: Frame(
                    x: row[3].doubleValue ?? 0,
                    y: row[4].doubleValue ?? 0,
                    width: row[5].doubleValue ?? 0,
                    height: row[6].doubleValue ?? 0
                ),
                title: row[7].stringValue,
                text: row[8].stringValue ?? "",
                sourceID: makeID(SourceID.self, row[9]),
                groupID: makeID(BlockID.self, row[10]),
                z: Int(row[11].intValue ?? 0),
                style: BlockStyle(
                    shape: row[12].stringValue.flatMap(BlockShape.init(rawValue:)) ?? .card,
                    tint: row[13].stringValue.flatMap(BlockTint.init(rawValue:)) ?? .plain,
                    fontScale: row[14].stringValue.flatMap(FontScale.init(rawValue:)) ?? .medium,
                    align: row[15].stringValue.flatMap(BlockAlign.init(rawValue:)) ?? .leading
                )
            )
        }

        for row in try box.rows("""
            SELECT id, canvas_id, from_id, to_id, label, bidirectional FROM relations;
            """) {
            guard let id = makeID(RelationID.self, row[0]),
                  let canvasID = makeID(CanvasID.self, row[1]),
                  let from = makeID(BlockID.self, row[2]),
                  let to = makeID(BlockID.self, row[3])
            else { continue }
            state.relations[id] = Relation(
                id: id,
                canvasID: canvasID,
                from: from,
                to: to,
                label: row[4].stringValue.flatMap(RelationLabel.init(rawValue:)) ?? .supports,
                bidirectional: (row[5].intValue ?? 0) != 0
            )
        }

        for row in try box.rows("SELECT id, name FROM tags;") {
            guard let id = makeID(TagID.self, row[0]) else { continue }
            state.tags[id] = Tag(id: id, name: row[1].stringValue ?? "")
        }

        for row in try box.rows("SELECT canvas_id, tag_id FROM canvas_tags;") {
            guard let canvasID = makeID(CanvasID.self, row[0]), let tagID = makeID(TagID.self, row[1]) else { continue }
            state.tagsByCanvas[canvasID, default: []].insert(tagID)
        }

        for row in try box.rows(
            "SELECT id, from_id, to_id, label, bidirectional, created_at FROM canvas_links;"
        ) {
            guard let id = makeID(CanvasLinkID.self, row[0]),
                  let from = makeID(CanvasID.self, row[1]),
                  let to = makeID(CanvasID.self, row[2])
            else { continue }
            state.canvasLinks[id] = CanvasLink(
                id: id,
                from: from,
                to: to,
                label: row[3].stringValue.flatMap(RelationLabel.init(rawValue:)) ?? .supports,
                bidirectional: (row[4].intValue ?? 0) != 0,
                createdAt: Date(timeIntervalSince1970: row[5].doubleValue ?? 0)
            )
        }

        return state
    }

    public func state(_ key: String) throws -> String? {
        try box.scalar("SELECT value FROM app_state WHERE key = ?;", [.text(key)]).stringValue
    }

    public func setState(_ key: String, _ value: String) throws {
        try box.run(
            "INSERT INTO app_state(key, value) VALUES(?, ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value;",
            [.text(key), .text(value)]
        )
    }

    // MARK: - 写

    /// 增量折叠一批事件（同一批 = 一个事务 = 一次 `last_seq` 推进）。
    public func apply(_ events: [Event], canvas canvasID: CanvasID) throws {
        guard !events.isEmpty else { return }
        try box.transaction {
            for event in events { try upsert(event, canvas: canvasID) }
            try deleteOrphanTags()
            try updateLastSeq(canvasID, events.last?.seq ?? 0)
        }
    }

    /// 整画布重建：撤销/重做后事件语义变了（要"跳过"被撤销的 ChangeSet），增量改不动。
    public func rebuild(_ canvas: CanvasID, from events: [Event], skipping skipped: Set<UUID>) throws {
        try box.transaction {
            try deleteRows(of: canvas)
            // 标签库是全局的：被撤销的只撤"挂到画布上"，同名标签对象其余画布还可能引用着
            for event in events where !skipped.contains(event.cs) || event.op.isTagCreate {
                try upsert(event, canvas: canvas)
            }
            try deleteOrphanTags()
            // last_seq 要算上被跳过的 bookkeeping 事件，否则每次启动都会以为"落后了"再重建一遍
            try updateLastSeq(canvas, events.last?.seq ?? 0)
        }
    }

    public func forget(_ canvas: CanvasID) throws {
        try box.transaction { try deleteRows(of: canvas, deleteIncomingLinks: true) }
    }

    /// 整库重建：撤销/重做全局标签变更（重命名/合并影响多张画布的标签引用）时用。
    /// 普通画布类事件按画布分块重放；全局标签事件统一放最后按时间顺序重放，
    /// 保证"基础上标签引用 → 全局合并/重命名"的因果顺序不受字典/流顺序影响。
    public func rebuildAll(
        _ streams: [CanvasID: [Event]],
        skipping: [CanvasID: Set<UUID>] = [:]
    ) throws {
        try box.transaction {
            try clearAllRows()
            let ids = streams.keys.sorted { $0.raw.uuidString < $1.raw.uuidString }
            var base: [(CanvasID, Event)] = []
            var global: [(CanvasID, Event)] = []
            for id in ids {
                let skip = skipping[id] ?? []
                for event in streams[id] ?? [] {
                    guard !event.op.isBookkeeping && (!skip.contains(event.cs) || event.op.isTagCreate) else { continue }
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
            for (id, event) in base { try upsert(event, canvas: id) }
            for (id, event) in global { try upsert(event, canvas: id) }
            for id in ids {
                try updateLastSeq(id, streams[id]?.last?.seq ?? 0)
            }
            try deleteOrphanTags()
        }
    }

    /// 标签表只留仍挂在某张画布上的行——孤儿行留着会卡死 `tags.name UNIQUE`：
    /// 之后同名重建的新标签 ID 插不进来，重启后标签就消失了。
    private func deleteOrphanTags() throws {
        try box.run("DELETE FROM tags WHERE id NOT IN (SELECT tag_id FROM canvas_tags);")
    }

    private func clearAllRows() throws {
        for table in ["canvas_links", "canvas_tags", "tags", "relations", "blocks", "sources", "canvases"] {
            try box.run("DELETE FROM \(table);")
        }
        if searchAvailable, (try? hasFTSTable()) == true {
            try box.run("DELETE FROM blocks_fts;")
        }
    }

    private func updateLastSeq(_ canvas: CanvasID, _ seq: Int) throws {
        try box.run(
            "UPDATE canvases SET last_seq = ? WHERE id = ?;",
            [.int(Int64(seq)), .text(canvas.raw.uuidString)]
        )
    }

    /// `deleteIncomingLinks`：删除画布时连指向它的跨画布关联一起清（事件带的关联在
    /// 自己的 `from` 流里）；rebuild 只用 from 方向，别家画布指向本画布的关联归别家。
    private func deleteRows(of canvas: CanvasID, deleteIncomingLinks: Bool = false) throws {
        deleteFTS(canvas: canvas)
        let key = SQLValue.text(canvas.raw.uuidString)
        if deleteIncomingLinks {
            try box.run("DELETE FROM canvas_links WHERE from_id = ? OR to_id = ?;", [key, key])
        } else {
            try box.run("DELETE FROM canvas_links WHERE from_id = ?;", [key])
        }
        try box.run(
            "DELETE FROM relations WHERE canvas_id = ? OR from_id IN (SELECT id FROM blocks WHERE canvas_id = ?);",
            [key, key]
        )
        try box.run("DELETE FROM blocks WHERE canvas_id = ?;", [key])
        // 分组块自己也是块，上面一条已经带走
        try box.run("DELETE FROM canvas_tags WHERE canvas_id = ?;", [key])
        try box.run("DELETE FROM canvases WHERE id = ?;", [key])
        try deleteOrphanTags()
    }

    // MARK: - 事件 → 行

    private func upsert(_ event: Event, canvas canvasID: CanvasID) throws {
        let ts = SQLValue.real(event.ts.timeIntervalSince1970)
        switch event.op {
        case .canvasCreate(let canvas):
            try box.run("""
                INSERT INTO canvases(id, title, w, h, created_at, updated_at, archived)
                VALUES(?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(id) DO UPDATE SET
                    title = excluded.title, w = excluded.w, h = excluded.h,
                    created_at = excluded.created_at, updated_at = excluded.updated_at,
                    archived = excluded.archived;
                """, [
                .text(canvas.id.raw.uuidString), .text(canvas.title),
                .real(canvas.size.width), .real(canvas.size.height),
                .real(canvas.createdAt.timeIntervalSince1970), .real(canvas.updatedAt.timeIntervalSince1970),
                .int(canvas.archived ? 1 : 0),
            ])

        case .canvasRename(let id, let title):
            try box.run("UPDATE canvases SET title = ?, updated_at = ? WHERE id = ?;",
                        [.text(title), ts, .text(id.raw.uuidString)])

        case .canvasResize(let id, let size):
            try box.run("UPDATE canvases SET w = ?, h = ?, updated_at = ? WHERE id = ?;",
                        [.real(size.width), .real(size.height), ts, .text(id.raw.uuidString)])

        case .canvasArchive(let id, let archived):
            try box.run("UPDATE canvases SET archived = ?, updated_at = ? WHERE id = ?;",
                        [.int(archived ? 1 : 0), ts, .text(id.raw.uuidString)])

        case .canvasDelete(let id):
            try deleteRows(of: id, deleteIncomingLinks: true)

        case .blockAdd(let block, let source):
            if let source {
                try box.run("""
                    INSERT INTO sources(id, kind, title, url, path, captured_at) VALUES(?, ?, ?, ?, ?, ?)
                    ON CONFLICT(id) DO UPDATE SET
                        kind = excluded.kind, title = excluded.title, url = excluded.url,
                        path = excluded.path, captured_at = excluded.captured_at;
                    """, [
                    .text(source.id.raw.uuidString), .text(source.kind.rawValue), .text(source.title),
                    source.url.map { .text($0) } ?? .null, source.path.map { .text($0) } ?? .null,
                    .real(source.capturedAt.timeIntervalSince1970),
                ])
            }
            try box.run("""
                INSERT INTO blocks(id, canvas_id, kind, x, y, w, h, title, text, source_id, group_id, z,
                                   shape, tint, font_scale, align)
                VALUES(?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(id) DO UPDATE SET
                    canvas_id = excluded.canvas_id, kind = excluded.kind,
                    x = excluded.x, y = excluded.y, w = excluded.w, h = excluded.h,
                    title = excluded.title, text = excluded.text,
                    source_id = excluded.source_id, group_id = excluded.group_id, z = excluded.z,
                    shape = excluded.shape, tint = excluded.tint,
                    font_scale = excluded.font_scale, align = excluded.align;
                """, [
                .text(block.id.raw.uuidString), .text(block.canvasID.raw.uuidString), .text(block.kind.rawValue),
                .real(block.frame.x), .real(block.frame.y), .real(block.frame.width), .real(block.frame.height),
                block.title.map { .text($0) } ?? .null, .text(block.text),
                block.sourceID.map { .text($0.raw.uuidString) } ?? .null,
                block.groupID.map { .text($0.raw.uuidString) } ?? .null,
                .int(Int64(block.z)),
                .text(block.style.shape.rawValue), .text(block.style.tint.rawValue),
                .text(block.style.fontScale.rawValue), .text(block.style.align.rawValue),
            ])
            syncFTS(blockID: block.id)

        case .blockTitle(let id, let title):
            try box.run("UPDATE blocks SET title = ? WHERE id = ?;",
                        [title.map { .text($0) } ?? .null, .text(id.raw.uuidString)])
            syncFTS(blockID: id)

        case .blockText(let id, let text):
            try box.run("UPDATE blocks SET text = ? WHERE id = ?;", [.text(text), .text(id.raw.uuidString)])
            syncFTS(blockID: id)

        case .blockStyle(let id, let style):
            try box.run("UPDATE blocks SET shape = ?, tint = ?, font_scale = ?, align = ? WHERE id = ?;", [
                .text(style.shape.rawValue), .text(style.tint.rawValue),
                .text(style.fontScale.rawValue), .text(style.align.rawValue),
                .text(id.raw.uuidString),
            ])

        case .blockZ(let updates):
            for update in updates {
                try box.run("UPDATE blocks SET z = ? WHERE id = ?;", [
                    .int(Int64(update.z)), .text(update.id.raw.uuidString),
                ])
            }

        case .blockFrames(let updates):
            for update in updates {
                try box.run("UPDATE blocks SET x = ?, y = ?, w = ?, h = ? WHERE id = ?;", [
                    .real(update.frame.x), .real(update.frame.y),
                    .real(update.frame.width), .real(update.frame.height),
                    .text(update.id.raw.uuidString),
                ])
            }

        case .blockDelete(let ids):
            for id in ids {
                let key = SQLValue.text(id.raw.uuidString)
                try box.run("DELETE FROM relations WHERE from_id = ? OR to_id = ?;", [key, key])
                try box.run("DELETE FROM blocks WHERE id = ?;", [key])
            }
            deleteFTS(blockIDs: ids)

        case .blockGroup(let ids, let group):
            for id in ids {
                try box.run("UPDATE blocks SET group_id = ? WHERE id = ?;", [
                    group.map { .text($0.raw.uuidString) } ?? .null,
                    .text(id.raw.uuidString),
                ])
            }

        case .relationAdd(let relation):
            try box.run("""
                INSERT INTO relations(id, canvas_id, from_id, to_id, label, bidirectional)
                VALUES(?, ?, ?, ?, ?, ?)
                ON CONFLICT(id) DO UPDATE SET
                    canvas_id = excluded.canvas_id, from_id = excluded.from_id, to_id = excluded.to_id,
                    label = excluded.label, bidirectional = excluded.bidirectional;
                """, [
                .text(relation.id.raw.uuidString), .text(relation.canvasID.raw.uuidString),
                .text(relation.from.raw.uuidString), .text(relation.to.raw.uuidString),
                .text(relation.label.rawValue), .int(relation.bidirectional ? 1 : 0),
            ])

        case .relationDelete(let id):
            try box.run("DELETE FROM relations WHERE id = ?;", [.text(id.raw.uuidString)])

        case .canvasLink(let link):
            try box.run("""
                INSERT INTO canvas_links(id, from_id, to_id, label, bidirectional, created_at)
                VALUES(?, ?, ?, ?, ?, ?)
                ON CONFLICT(id) DO UPDATE SET
                    from_id = excluded.from_id, to_id = excluded.to_id,
                    label = excluded.label, bidirectional = excluded.bidirectional,
                    created_at = excluded.created_at;
                """, [
                .text(link.id.raw.uuidString), .text(link.from.raw.uuidString), .text(link.to.raw.uuidString),
                .text(link.label.rawValue), .int(link.bidirectional ? 1 : 0),
                .real(link.createdAt.timeIntervalSince1970),
            ])

        case .canvasUnlink(let id):
            try box.run("DELETE FROM canvas_links WHERE id = ?;", [.text(id.raw.uuidString)])

        case .tagCreate(let tag):
            // 同名不同 ID 只可能是残留在库里的孤儿行：显式清掉它再写，不再 INSERT OR IGNORE 静默丢新标签。
            // 同 ID 重复出现（整库重建时各画布流各带一次）仍按幂等更新。
            let key = SQLValue.text(tag.id.raw.uuidString)
            let name = SQLValue.text(tag.name)
            for row in try box.rows("SELECT id FROM tags WHERE name = ? AND id <> ?;", [name, key]) {
                guard let stale = row.first?.stringValue else { continue }
                let staleKey = SQLValue.text(stale)
                let refs = try box.scalar("SELECT COUNT(*) FROM canvas_tags WHERE tag_id = ?;", [staleKey]).intValue ?? 0
                guard refs == 0 else {
                    throw ProjectionError.tagNameConflict(name: tag.name)
                }
                try box.run("DELETE FROM tags WHERE id = ?;", [staleKey])
            }
            try box.run(
                "INSERT INTO tags(id, name) VALUES(?, ?) ON CONFLICT(id) DO UPDATE SET name = excluded.name;",
                [key, name]
            )

        case .tagsSet(let id, let tagIDs):
            let key = SQLValue.text(id.raw.uuidString)
            try box.run("DELETE FROM canvas_tags WHERE canvas_id = ?;", [key])
            for tagID in tagIDs {
                try box.run("INSERT OR IGNORE INTO canvas_tags(canvas_id, tag_id) VALUES(?, ?);",
                            [key, .text(tagID.raw.uuidString)])
            }

        case .tagRename(let id, let name):
            try box.run("UPDATE tags SET name = ? WHERE id = ?;",
                        [.text(name), .text(id.raw.uuidString)])

        case .tagMerge(let from, let to):
            let source = SQLValue.text(from.raw.uuidString)
            let target = SQLValue.text(to.raw.uuidString)
            // 目标上已同时挂着的画布按主键去重：先改写（忽略冲突），再清掉残留的 from 行
            try box.run("UPDATE OR IGNORE canvas_tags SET tag_id = ? WHERE tag_id = ?;", [target, source])
            try box.run("DELETE FROM canvas_tags WHERE tag_id = ?;", [source])
            try box.run("DELETE FROM tags WHERE id = ?;", [source])

        case .undo, .redo:
            break // 状态由 rebuild 的 skipping 决定，投影层不增量处理
        }
        _ = canvasID
    }

    private func makeID<K: EntityKind>(_ type: ID<K>.Type, _ value: SQLValue) -> ID<K>? {
        guard let raw = value.stringValue, let uuid = UUID(uuidString: raw) else { return nil }
        return ID<K>(raw: uuid)
    }
}
