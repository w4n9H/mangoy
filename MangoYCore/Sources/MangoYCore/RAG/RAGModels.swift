import Foundation

/// P5.1 §3.1：RAG 读取范围。应用内来自搜索面范围条，外部来自 `ServiceConfig.readScope`。
///
/// - `tags == nil`：不限标签；`tags` 为空集：什么都不允许（「仅指定标签」但标签全被删光）。
/// - `canvas`：只在单张画布内问（目前 UI 不用，留给外部按画布收窄）。
public struct AskScope: Hashable, Sendable {
    public var includeArchived: Bool
    public var tags: Set<TagID>?
    public var canvas: CanvasID?

    public init(includeArchived: Bool = false, tags: Set<TagID>? = nil, canvas: CanvasID? = nil) {
        self.includeArchived = includeArchived
        self.tags = tags
        self.canvas = canvas
    }

    /// 两个范围的交集：归档必须都允许；标签取交集（nil 表示不限）；画布不同则得到空范围（空标签集）。
    public static func intersect(_ a: AskScope, _ b: AskScope) -> AskScope {
        let archived = a.includeArchived && b.includeArchived
        let tags: Set<TagID>?
        switch (a.tags, b.tags) {
        case (nil, nil): tags = nil
        case (let x?, nil): tags = x
        case (nil, let y?): tags = y
        case (let x?, let y?): tags = x.intersection(y)
        }
        if let ca = a.canvas, let cb = b.canvas, ca != cb {
            return AskScope(includeArchived: archived, tags: [], canvas: nil)
        }
        return AskScope(includeArchived: archived, tags: tags, canvas: a.canvas ?? b.canvas)
    }
}

public struct CitationSource: Hashable, Sendable {
    public let title: String
    public let url: String?
    public let capturedAt: Date

    public init(title: String, url: String?, capturedAt: Date) {
        self.title = title
        self.url = url
        self.capturedAt = capturedAt
    }
}

/// 回答里的一条引用：编号 1..m，与正文里的 `[n]` 一致。
public struct Citation: Hashable, Sendable {
    public let index: Int
    public let canvas: CanvasID
    public let canvasTitle: String
    public let block: BlockID
    public let blockTitle: String?
    public let snippet: String
    public let source: CitationSource?

    public init(index: Int, canvas: CanvasID, canvasTitle: String, block: BlockID,
                blockTitle: String?, snippet: String, source: CitationSource?) {
        self.index = index
        self.canvas = canvas
        self.canvasTitle = canvasTitle
        self.block = block
        self.blockTitle = blockTitle
        self.snippet = snippet
        self.source = source
    }
}

/// 检索候选（进入相关性筛选 / 回答证据之前的内部形状）：带完整正文，引用输出由 Engine 落成 `Citation`。
public struct Passage: Hashable, Sendable {
    public let canvas: CanvasID
    public let canvasTitle: String
    public let block: BlockID
    public let blockTitle: String?
    public let body: String
    public let snippet: String
    public let source: CitationSource?
    /// 命中词在 `body` 里的 UTF-16 范围（证据窗口以它为中心）
    public let hitRange: Range<Int>?

    public init(canvas: CanvasID, canvasTitle: String, block: BlockID, blockTitle: String?,
                body: String, snippet: String, source: CitationSource?,
                hitRange: Range<Int>? = nil) {
        self.canvas = canvas
        self.canvasTitle = canvasTitle
        self.block = block
        self.blockTitle = blockTitle
        self.body = body
        self.snippet = snippet
        self.source = source
        self.hitRange = hitRange
    }

    public func citation(index: Int) -> Citation {
        Citation(index: index, canvas: canvas, canvasTitle: canvasTitle, block: block,
                 blockTitle: blockTitle, snippet: snippet, source: source)
    }
}

public struct RAGConflict: Hashable, Sendable {
    public let summary: String
    public let citations: [Int]

    public init(summary: String, citations: [Int]) {
        self.summary = summary
        self.citations = citations
    }
}

public struct GateSummary: Hashable, Sendable {
    public let judged: Int
    public let kept: Int
    public let threshold: Int

    public init(judged: Int, kept: Int, threshold: Int) {
        self.judged = judged
        self.kept = kept
        self.threshold = threshold
    }
}

/// P5.1b：提问进度阶段（UI 两行进度文案：召回+筛选 / 整理回答）。
public enum RAGPhase: Sendable, Equatable {
    case retrieving
    case answering
}

public enum RAGVerdict: String, Sendable {
    case answered
    case refused
}

public enum RefusalReason: String, Sendable, Equatable {
    case noHits
    case noRelevant
    case insufficient
    case noValidCitations
}

public struct RAGAnswer: Hashable, Sendable {
    public let question: String
    public let verdict: RAGVerdict
    /// refused 时为固定拒绝文案（非模型生成）
    public let answer: String
    public let citations: [Citation]
    public let conflicts: [RAGConflict]
    /// refused 时最多 3 条原样命中（未生成回答）
    public let nearby: [Citation]
    public let reason: RefusalReason?
    /// noHits 时为 nil（没走到裁判）
    public let gate: GateSummary?
    public let scopeSummary: String
    /// 裁判 + 回答（含重试）usage 之和
    public let usage: ChatUsage
    public let model: String?

    public init(question: String, verdict: RAGVerdict, answer: String, citations: [Citation],
                conflicts: [RAGConflict], nearby: [Citation], reason: RefusalReason?,
                gate: GateSummary?, scopeSummary: String, usage: ChatUsage, model: String?) {
        self.question = question
        self.verdict = verdict
        self.answer = answer
        self.citations = citations
        self.conflicts = conflicts
        self.nearby = nearby
        self.reason = reason
        self.gate = gate
        self.scopeSummary = scopeSummary
        self.usage = usage
        self.model = model
    }
}

public enum RAGError: Error, Equatable, LocalizedError {
    case emptyQuestion
    case modelUnavailable(String)
    case modelFailed(String)
    case badOutput(String)
    case cancelled

    public var errorDescription: String? {
        switch self {
        case .emptyQuestion: return "问题不能为空，也不超过 2000 字"
        case .modelUnavailable(let why): return why
        case .modelFailed(let why): return "模型调用失败：\(why)"
        case .badOutput(let why): return "这次没生成出可校验的回答：\(why)"
        case .cancelled: return "已取消"
        }
    }
}

/// 固定拒答文案（P5.1 §3.3）：拒绝理由不是模型写的，单测直接比对这些常量。
public enum RAGCopy {
    public static let followUpHint = "试试换个问法，或放宽读取范围"

    public static func refusalText(_ reason: RefusalReason, scopeSummary: String) -> String {
        switch reason {
        case .noHits:
            return "在 \(scopeSummary) 里没有找到和这个问题相关的内容。"
        case .noRelevant:
            return "库里找到了一些内容，但没有哪一段足以回答这个问题。"
        case .insufficient:
            return "根据库里的内容，还不足以回答这个问题。"
        case .noValidCitations:
            return "这次生成的内容没有可核对的来源，已丢弃。"
        }
    }
}
