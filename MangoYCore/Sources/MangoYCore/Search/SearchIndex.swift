import Foundation

/// 搜索范围（P4 §6）：默认只搜非归档画布；可按标签或单张画布收窄。
public struct SearchScope: Hashable, Sendable {
    public var includeArchived: Bool
    public var tag: TagID?
    public var canvas: CanvasID?

    public init(includeArchived: Bool = false, tag: TagID? = nil, canvas: CanvasID? = nil) {
        self.includeArchived = includeArchived
        self.tag = tag
        self.canvas = canvas
    }
}

/// 一条命中：块原文与首个命中在 `body` 里的 UTF-16 区间（片段/高亮由 UI 截，不靠 SQLite snippet）。
public struct BlockHit: Hashable, Sendable {
    public let canvas: CanvasID
    public let block: BlockID
    public let title: String?
    public let body: String
    public let range: Range<Int>?

    public init(canvas: CanvasID, block: BlockID, title: String?, body: String, range: Range<Int>?) {
        self.canvas = canvas
        self.block = block
        self.title = title
        self.body = body
        self.range = range
    }
}

public enum SearchStatus: Equatable, Sendable {
    case ready
    /// 索引缺失/损坏/不可用：画布仍照常打开，搜索面提示 + 给「重建索引」
    case broken(String)
}

public enum SearchError: Error, Equatable, CustomStringConvertible {
    case unavailable

    public var description: String {
        switch self {
        case .unavailable: return "当前系统的 SQLite 不含 FTS5 全文索引"
        }
    }
}

/// P4 §4.1 全文检索：读投影里的 `blocks_fts`（不读事件流），随时可从 `blocks` 表重建。
public enum SearchIndex {
    /// 切词/表结构口径版本：变了 → 启动全部重建
    public static let version = 1

    /// FTS5 可用性探测（极老/裁剪过的系统 SQLite 可能没编进来）
    public static func isAvailable() -> Bool {
        guard let probe = try? SQLiteBox(path: ":memory:") else { return false }
        do {
            try probe.execute("CREATE VIRTUAL TABLE t USING fts5(x);")
            return true
        } catch {
            return false
        }
    }

    /// 启动/进入搜索前调一次：版本不符自动重建；索引缺失或损坏只报 `.broken`，等用户点「重建索引」。
    @MainActor
    public static func prepare(projection: Projection) throws -> SearchStatus {
        guard isAvailable() else { return .broken(SearchError.unavailable.description) }
        do {
            guard try projection.hasFTSTable() else { return .broken("全文索引缺失") }
            if let fault = projection.searchFault { return .broken(fault) }
            try projection.probeFTSTable()
            let stored = try projection.searchMeta("index_version")
            if stored != String(version) {
                try rebuild(projection: projection)
            }
            return .ready
        } catch {
            return .broken("全文索引异常：\(error)")
        }
    }

    /// 丢表重灌（版本不符 / 用户点重建 / 损坏修复都走这里）
    @MainActor
    public static func rebuild(projection: Projection) throws {
        guard isAvailable() else { throw SearchError.unavailable }
        try projection.rebuildSearchIndex()
    }

    /// 查询。任何索引错误都吞成空结果（状态由 `prepare` 管），不让搜索把 App 弄崩。
    @MainActor
    public static func search(_ query: String, scope: SearchScope = SearchScope(),
                              limit: Int = 50, in projection: Projection) -> [BlockHit] {
        guard let prepared = try? SearchRows.query(query, scope: scope, limit: limit, in: projection) else {
            return []
        }
        return prepared
    }

    /// 命中总数（不受 limit 截断，用于「在 N 张画布中找到 M 条」）
    @MainActor
    public static func count(_ query: String, scope: SearchScope = SearchScope(),
                             in projection: Projection) -> Int {
        (try? SearchRows.count(query, scope: scope, in: projection)) ?? 0
    }

    /// P5.1 RAG 召回：问题 token 以 OR 组合 + bm25 排序；范围由调用方算好的允许画布集合决定
    /// （`nil` = 不限画布）。只是候选池，能否进回答由 `RelevanceGate` 决定。
    @MainActor
    public static func recall(_ query: String, allowedCanvasIDs: Set<CanvasID>?,
                              limit: Int, in projection: Projection) -> [BlockHit] {
        (try? SearchRows.recall(query, allowedCanvasIDs: allowedCanvasIDs, limit: limit, in: projection)) ?? []
    }
}

/// P5.1：把「允许画布集合 + OR 召回」接到 `CanvasStore`（读投影，不碰事件流）。
extension CanvasStore {
    func recallSearch(_ query: String, allowedCanvasIDs: Set<CanvasID>?, limit: Int) -> [BlockHit] {
        guard let projection else { return [] }
        return SearchIndex.recall(query, allowedCanvasIDs: allowedCanvasIDs, limit: limit, in: projection)
    }
}

enum SearchRows {
    @MainActor
    static func query(_ raw: String, scope: SearchScope, limit: Int, in projection: Projection) throws -> [BlockHit] {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, limit > 0 else { return [] }
        let rows: [[SQLValue]]
        let terms: [String]
        if SearchTokenizer.isShortQuery(trimmed) {
            let term = SearchTokenizer.normalize(trimmed).replacingOccurrences(of: " ", with: "")
            guard !term.isEmpty else { return [] }
            terms = [term]
            rows = try projection.searchBlocks(like: term, scope: scope, limit: limit)
        } else {
            guard let expression = SearchTokenizer.matchExpression(for: trimmed) else { return [] }
            terms = SearchTokenizer.tokens(trimmed)
            rows = try projection.searchBlocks(match: expression, scope: scope, limit: limit)
        }
        return rows.compactMap { hit(from: $0, terms: terms) }
    }

    /// 召回：token OR 组合（FTS，bm25 排序）或短查询 LIKE 回退；返回顺序即候选排序。
    @MainActor
    static func recall(_ raw: String, allowedCanvasIDs: Set<CanvasID>?, limit: Int,
                       in projection: Projection) throws -> [BlockHit] {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, limit > 0 else { return [] }
        if let allowedCanvasIDs, allowedCanvasIDs.isEmpty { return [] }
        let rows: [[SQLValue]]
        let terms: [String]
        if SearchTokenizer.isShortQuery(trimmed) {
            let term = SearchTokenizer.normalize(trimmed).replacingOccurrences(of: " ", with: "")
            guard !term.isEmpty else { return [] }
            terms = [term]
            rows = try projection.ragRecallBlocks(like: term, allowedCanvasIDs: allowedCanvasIDs, limit: limit)
        } else {
            guard let expression = SearchTokenizer.orMatchExpression(for: trimmed) else { return [] }
            terms = SearchTokenizer.tokens(trimmed)
            rows = try projection.ragRecallBlocks(match: expression, allowedCanvasIDs: allowedCanvasIDs, limit: limit)
        }
        return rows.compactMap { hit(from: $0, terms: terms) }
    }

    static func hit(from row: [SQLValue], terms: [String]) -> BlockHit? {
        guard let blockRaw = row.first?.stringValue, let blockUUID = UUID(uuidString: blockRaw),
              let canvasRaw = row.count > 1 ? row[1].stringValue : nil,
              let canvasUUID = UUID(uuidString: canvasRaw),
              let body = row.count > 3 ? row[3].stringValue : nil
        else { return nil }
        let title = row.count > 2 ? row[2].stringValue : nil
        return BlockHit(
            canvas: CanvasID(raw: canvasUUID),
            block: BlockID(raw: blockUUID),
            title: (title?.isEmpty ?? true) ? nil : title,
            body: body,
            range: firstRange(in: body, terms: terms)
        )
    }

    @MainActor
    static func count(_ raw: String, scope: SearchScope, in projection: Projection) throws -> Int {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return 0 }
        if SearchTokenizer.isShortQuery(trimmed) {
            let term = SearchTokenizer.normalize(trimmed).replacingOccurrences(of: " ", with: "")
            guard !term.isEmpty else { return 0 }
            return try projection.countBlocks(like: term, scope: scope)
        }
        guard let expression = SearchTokenizer.matchExpression(for: trimmed) else { return 0 }
        return try projection.countBlocks(match: expression, scope: scope)
    }

    /// 命中词里最早出现在原文的那一处（大小写不敏感；返回 UTF-16 偏移）
    static func firstRange(in body: String, terms: [String]) -> Range<Int>? {
        guard !body.isEmpty, !terms.isEmpty else { return nil }
        let ns = body as NSString
        var best: NSRange?
        for term in terms {
            let found = ns.range(of: term, options: [.caseInsensitive])
            guard found.location != NSNotFound else { continue }
            if let current = best {
                if found.location < current.location { best = found }
            } else {
                best = found
            }
        }
        guard let best else { return nil }
        return best.location..<(best.location + best.length)
    }
}

// MARK: - Projection 的 FTS 侧（与投影同事务维护，可随时从 blocks 表重建）

extension Projection {
    static let ftsCreateSQL = """
    CREATE VIRTUAL TABLE IF NOT EXISTS blocks_fts USING fts5(
        block_id UNINDEXED,
        canvas_id UNINDEXED,
        title,
        body,
        tokens,
        tokenize = 'unicode61'
    );
    """

    func hasFTSTable() throws -> Bool {
        !(try box.rows("SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = 'blocks_fts';")).isEmpty
    }

    func probeFTSTable() throws {
        _ = try box.rows("SELECT rowid FROM blocks_fts LIMIT 1;")
    }

    func searchMeta(_ key: String) throws -> String? {
        try box.scalar("SELECT value FROM search_meta WHERE key = ?;", [.text(key)]).stringValue
    }

    func setSearchMeta(_ key: String, _ value: String) throws {
        try box.run(
            "INSERT INTO search_meta(key, value) VALUES(?, ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value;",
            [.text(key), .text(value)]
        )
    }

    /// 建表（migrate 时调；FTS5 不可用会抛，由调用方降级）
    func ensureFTSTable() throws {
        try box.execute(Self.ftsCreateSQL)
        try probeFTSTable()
    }

    /// 丢表重建 + 从 `blocks` 表全量回填 + 写版本号（一个事务）
    func rebuildSearchIndex() throws {
        try box.transaction {
            try dropFTSTable()
            try box.execute(Self.ftsCreateSQL)
            let rows = try box.rows("SELECT id, canvas_id, title, text FROM blocks;")
            for row in rows {
                guard let block = row.first?.stringValue,
                      let canvas = row.count > 1 ? row[1].stringValue : nil,
                      let text = row.count > 3 ? row[3].stringValue : nil
                else { continue }
                let title = row[2].stringValue ?? ""
                try insertFTS(blockID: block, canvasID: canvas, title: title, body: text)
            }
            try setSearchMeta("index_version", String(SearchIndex.version))
        }
        searchAvailable = true
        searchFault = nil
    }

    private func dropFTSTable() throws {
        // 正常丢虚拟表会连 shadow 表一起删；损坏时 DROP 可能先失败，再兜底清 shadow
        try? box.execute("DROP TABLE IF EXISTS blocks_fts;")
        if try hasFTSTable() {
            for shadow in ["blocks_fts_data", "blocks_fts_idx", "blocks_fts_content",
                           "blocks_fts_docsize", "blocks_fts_config"] {
                try? box.execute("DROP TABLE IF EXISTS \(shadow);")
            }
            try? box.execute("DROP TABLE IF EXISTS blocks_fts;")
        }
    }

    private func insertFTS(blockID: String, canvasID: String, title: String, body: String) throws {
        let tokens = SearchTokenizer.indexString(title + "\n" + body)
        try box.run(
            "INSERT INTO blocks_fts(block_id, canvas_id, title, body, tokens) VALUES(?, ?, ?, ?, ?);",
            [.text(blockID), .text(canvasID), .text(title), .text(body), .text(tokens)]
        )
    }

    /// 单个块投影写后重灌它的 FTS 行。**失败只记 fault 不抛**：
    /// 索引是派生数据，不能因为索引坏了把画布自己的投影事务也回滚掉（P4 §4.1「不挡启动」）。
    func syncFTS(blockID: BlockID) {
        guard searchAvailable, searchFault == nil else { return }
        do {
            let key = blockID.raw.uuidString
            try box.run("DELETE FROM blocks_fts WHERE block_id = ?;", [.text(key)])
            guard let row = try box.rows("SELECT canvas_id, title, text FROM blocks WHERE id = ?;", [.text(key)]).first,
                  let canvas = row.first?.stringValue,
                  let text = row.count > 2 ? row[2].stringValue : nil
            else { return }
            let title = row[1].stringValue ?? ""
            try insertFTS(blockID: key, canvasID: canvas, title: title, body: text)
        } catch {
            searchFault = "更新全文索引失败：\(error)"
        }
    }

    func deleteFTS(blockIDs: [BlockID]) {
        guard searchAvailable else { return }
        do {
            for id in blockIDs {
                try box.run("DELETE FROM blocks_fts WHERE block_id = ?;", [.text(id.raw.uuidString)])
            }
        } catch {
            searchFault = "清理全文索引失败：\(error)"
        }
    }

    func deleteFTS(canvas: CanvasID) {
        guard searchAvailable else { return }
        do {
            try box.run("DELETE FROM blocks_fts WHERE canvas_id = ?;", [.text(canvas.raw.uuidString)])
        } catch {
            searchFault = "清理全文索引失败：\(error)"
        }
    }

    // MARK: - 查询

    func searchBlocks(match expression: String, scope: SearchScope, limit: Int) throws -> [[SQLValue]] {
        try box.rows(
            """
            SELECT blocks_fts.block_id, blocks_fts.canvas_id, blocks_fts.title, blocks_fts.body
            FROM blocks_fts
            JOIN blocks b ON b.id = blocks_fts.block_id
            JOIN canvases c ON c.id = blocks_fts.canvas_id
            WHERE blocks_fts MATCH ?
              AND (? = 1 OR c.archived = 0)
              AND (? IS NULL OR EXISTS(
                    SELECT 1 FROM canvas_tags ct
                    WHERE ct.canvas_id = blocks_fts.canvas_id AND ct.tag_id = ?))
              AND (? IS NULL OR blocks_fts.canvas_id = ?)
            ORDER BY bm25(blocks_fts, 0.0, 0.0, 2.0, 1.0, 1.0), c.updated_at DESC
            LIMIT ?;
            """,
            scopeBinds(expression: expression, scope: scope) + [.int(Int64(limit))]
        )
    }

    func countBlocks(match expression: String, scope: SearchScope) throws -> Int {
        Int(try box.scalar(
            """
            SELECT COUNT(*)
            FROM blocks_fts
            JOIN blocks b ON b.id = blocks_fts.block_id
            JOIN canvases c ON c.id = blocks_fts.canvas_id
            WHERE blocks_fts MATCH ?
              AND (? = 1 OR c.archived = 0)
              AND (? IS NULL OR EXISTS(
                    SELECT 1 FROM canvas_tags ct
                    WHERE ct.canvas_id = blocks_fts.canvas_id AND ct.tag_id = ?))
              AND (? IS NULL OR blocks_fts.canvas_id = ?);
            """,
            scopeBinds(expression: expression, scope: scope)
        ).intValue ?? 0)
    }

    func searchBlocks(like term: String, scope: SearchScope, limit: Int) throws -> [[SQLValue]] {
        let pattern = "%\(likeEscape(term))%"
        return try box.rows(
            """
            SELECT b.id, b.canvas_id, b.title, b.text
            FROM blocks b
            JOIN canvases c ON c.id = b.canvas_id
            WHERE (b.title LIKE ? ESCAPE '\\' OR b.text LIKE ? ESCAPE '\\')
              AND (? = 1 OR c.archived = 0)
              AND (? IS NULL OR EXISTS(
                    SELECT 1 FROM canvas_tags ct
                    WHERE ct.canvas_id = b.canvas_id AND ct.tag_id = ?))
              AND (? IS NULL OR b.canvas_id = ?)
            ORDER BY c.updated_at DESC
            LIMIT ?;
            """,
            [.text(pattern), .text(pattern)] + scopeBinds(expression: nil, scope: scope) + [.int(Int64(limit))]
        )
    }

    func countBlocks(like term: String, scope: SearchScope) throws -> Int {
        let pattern = "%\(likeEscape(term))%"
        return Int(try box.scalar(
            """
            SELECT COUNT(*)
            FROM blocks b
            JOIN canvases c ON c.id = b.canvas_id
            WHERE (b.title LIKE ? ESCAPE '\\' OR b.text LIKE ? ESCAPE '\\')
              AND (? = 1 OR c.archived = 0)
              AND (? IS NULL OR EXISTS(
                    SELECT 1 FROM canvas_tags ct
                    WHERE ct.canvas_id = b.canvas_id AND ct.tag_id = ?))
              AND (? IS NULL OR b.canvas_id = ?);
            """,
            [.text(pattern), .text(pattern)] + scopeBinds(expression: nil, scope: scope)
        ).intValue ?? 0)
    }

    /// MATCH 的绑定排在 LIKE 的两处 pattern 之后；不用 MATCH 的查询表达式传 nil 不参与绑定。
    private func scopeBinds(expression: String?, scope: SearchScope) -> [SQLValue] {
        var binds: [SQLValue] = []
        if let expression { binds.append(.text(expression)) }
        binds.append(.int(scope.includeArchived ? 1 : 0))
        if let tag = scope.tag {
            binds.append(.text(tag.raw.uuidString))
            binds.append(.text(tag.raw.uuidString))
        } else {
            binds.append(.null)
            binds.append(.null)
        }
        if let canvas = scope.canvas {
            binds.append(.text(canvas.raw.uuidString))
            binds.append(.text(canvas.raw.uuidString))
        } else {
            binds.append(.null)
            binds.append(.null)
        }
        return binds
    }

    private func likeEscape(_ raw: String) -> String {
        raw.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "%", with: "\\%")
            .replacingOccurrences(of: "_", with: "\\_")
    }
}
