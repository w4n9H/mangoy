import Foundation

public struct Retrieval: Hashable, Sendable {
    public let passages: [Passage]
    public let scopeSummary: String
    public let allowedCanvasCount: Int

    public init(passages: [Passage], scopeSummary: String, allowedCanvasCount: Int) {
        self.passages = passages
        self.scopeSummary = scopeSummary
        self.allowedCanvasCount = allowedCanvasCount
    }
}

/// P5.1 §3.1：FTS5 候选池（问题 token 以 OR 组合、bm25 排序、按范围过滤、每画布上限、截到 recallLimit）。
/// 产物只是候选——能否进回答由 RelevanceGate 决定。
public enum Retriever {
    @MainActor
    public static func retrieve(
        question: String,
        scope: AskScope,
        config: RAGConfig,
        in store: CanvasStore
    ) -> Retrieval {
        let trimmed = question.trimmingCharacters(in: .whitespacesAndNewlines)
        let allCanvases = store.canvases(includingArchived: true)
        let base = allCanvases.filter { scope.includeArchived || !$0.archived }

        var allowed = base
        if let tags = scope.tags {
            if tags.isEmpty {
                allowed = []
            } else {
                allowed = base.filter { canvas in
                    store.tags(of: canvas.id).contains { tags.contains($0.id) }
                }
            }
        }
        if let single = scope.canvas {
            allowed = allowed.filter { $0.id == single }
        }
        let allowedIDs = Set(allowed.map(\.id))
        let scopeSummary = summary(scope: scope, allowedCount: allowed.count)

        guard !trimmed.isEmpty, !allowedIDs.isEmpty else {
            return Retrieval(passages: [], scopeSummary: scopeSummary, allowedCanvasCount: allowed.count)
        }

        // 全部画布都允许时不带 IN 列表（避免超长绑定）；否则把允许集合下推到 SQL
        let canvasFilter: Set<CanvasID>? = allowedIDs.count == allCanvases.count ? nil : allowedIDs
        let fetchLimit = min(500, max(120, config.recallLimit * config.perCanvasLimit * 4))
        let hits = store.recallSearch(trimmed, allowedCanvasIDs: canvasFilter, limit: fetchLimit)

        var perCanvas: [CanvasID: Int] = [:]
        var passages: [Passage] = []
        for hit in hits {
            guard passages.count < config.recallLimit else { break }
            let used = perCanvas[hit.canvas, default: 0]
            guard used < config.perCanvasLimit else { continue }
            guard allowedIDs.contains(hit.canvas),
                  let canvas = store.canvas(hit.canvas),
                  let block = store.block(hit.block) else { continue }
            perCanvas[hit.canvas] = used + 1
            let source = block.sourceID.flatMap { store.source($0) }.map {
                CitationSource(title: $0.title, url: $0.url, capturedAt: $0.capturedAt)
            }
            passages.append(Passage(
                canvas: hit.canvas,
                canvasTitle: canvas.title,
                block: hit.block,
                blockTitle: (block.title?.isEmpty ?? true) ? nil : block.title,
                body: hit.body,
                snippet: snippet(body: hit.body, range: hit.range),
                source: source,
                hitRange: hit.range
            ))
        }
        return Retrieval(passages: passages, scopeSummary: scopeSummary, allowedCanvasCount: allowed.count)
    }

    static func summary(scope: AskScope, allowedCount: Int) -> String {
        if let tags = scope.tags {
            if tags.isEmpty { return "所选标签（0 张画布）" }
            return "标签筛选（\(allowedCount) 张画布）"
        }
        if scope.includeArchived {
            return "全部 \(allowedCount) 张画布（含归档）"
        }
        return "全部 \(allowedCount) 张非归档画布"
    }

    /// 命中处前后各 ~60 字（UTF-16 偏移来自 FTS 查询）；无命中位置取前 120 字。
    static func snippet(body: String, range: Range<Int>?) -> String {
        guard !body.isEmpty else { return "" }
        let ns = body as NSString
        let length = ns.length
        var lower = 0
        var upper = min(length, 120)
        if let range, range.lowerBound >= 0, range.lowerBound < length {
            lower = max(0, range.lowerBound - 60)
            upper = min(length, min(range.upperBound, length) + 60)
        }
        guard upper > lower else { return "" }
        // 对齐到组合字符边界，避免切在代理对中间
        let lowerSafe = ns.rangeOfComposedCharacterSequence(at: lower).location
        let upperProbe = max(lowerSafe, upper - 1)
        let upperSafe = ns.rangeOfComposedCharacterSequence(at: min(upperProbe, length - 1))
        let finalUpper = min(length, upperSafe.location + upperSafe.length)
        guard finalUpper > lowerSafe else { return "" }
        var piece = ns.substring(with: NSRange(location: lowerSafe, length: finalUpper - lowerSafe))
        if lowerSafe > 0 { piece = "…" + piece }
        if finalUpper < length { piece += "…" }
        return piece
    }
}

// MARK: - 召回查询：读投影 FTS，OR 组合，按允许画布集合过滤

extension Projection {
    /// `allowedCanvasIDs == nil` 表示不限画布；归档与否由调用方用集合决定（不在这条 SQL 里判）。
    func ragRecallBlocks(match expression: String, allowedCanvasIDs: Set<CanvasID>?, limit: Int) throws -> [[SQLValue]] {
        var sql = """
        SELECT blocks_fts.block_id, blocks_fts.canvas_id, blocks_fts.title, blocks_fts.body
        FROM blocks_fts
        JOIN blocks b ON b.id = blocks_fts.block_id
        JOIN canvases c ON c.id = blocks_fts.canvas_id
        WHERE blocks_fts MATCH ?
        """
        var binds: [SQLValue] = [.text(expression)]
        if let ids = allowedCanvasIDs {
            let marks = Array(repeating: "?", count: ids.count).joined(separator: ",")
            sql += " AND blocks_fts.canvas_id IN (\(marks))"
            for id in ids.sorted(by: { $0.raw.uuidString < $1.raw.uuidString }) {
                binds.append(.text(id.raw.uuidString))
            }
        }
        sql += " ORDER BY bm25(blocks_fts, 0.0, 0.0, 2.0, 1.0, 1.0), c.updated_at DESC LIMIT ?;"
        binds.append(.int(Int64(limit)))
        return try box.rows(sql, binds)
    }

    func ragRecallBlocks(like term: String, allowedCanvasIDs: Set<CanvasID>?, limit: Int) throws -> [[SQLValue]] {
        let pattern = "%\(ragLikeEscape(term))%"
        var sql = """
        SELECT b.id, b.canvas_id, b.title, b.text
        FROM blocks b
        JOIN canvases c ON c.id = b.canvas_id
        WHERE (b.title LIKE ? ESCAPE '\\' OR b.text LIKE ? ESCAPE '\\')
        """
        var binds: [SQLValue] = [.text(pattern), .text(pattern)]
        if let ids = allowedCanvasIDs {
            let marks = Array(repeating: "?", count: ids.count).joined(separator: ",")
            sql += " AND b.canvas_id IN (\(marks))"
            for id in ids.sorted(by: { $0.raw.uuidString < $1.raw.uuidString }) {
                binds.append(.text(id.raw.uuidString))
            }
        }
        sql += " ORDER BY c.updated_at DESC LIMIT ?;"
        binds.append(.int(Int64(limit)))
        return try box.rows(sql, binds)
    }

    private func ragLikeEscape(_ raw: String) -> String {
        raw.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "%", with: "\\%")
            .replacingOccurrences(of: "_", with: "\\_")
    }
}
