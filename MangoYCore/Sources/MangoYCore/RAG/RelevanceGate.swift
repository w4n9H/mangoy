import Foundation

public struct GateJudgment: Hashable, Sendable {
    public let candidateIndex: Int
    public let relevant: Bool
    public let score: Int
    public let reason: String?

    public init(candidateIndex: Int, relevant: Bool, score: Int, reason: String? = nil) {
        self.candidateIndex = candidateIndex
        self.relevant = relevant
        self.score = score
        self.reason = reason
    }
}

public struct GateResult: Sendable {
    /// 通过筛选的候选（分数降序，同分保持召回序）
    public let kept: [Passage]
    /// 实际送裁的候选数（≤ `RelevanceGate.maxCandidates`）
    public let judgedCount: Int
    public let rejectedCount: Int
    public let judgments: [GateJudgment]
    public let usage: ChatUsage

    public init(kept: [Passage], judgedCount: Int, rejectedCount: Int,
                judgments: [GateJudgment], usage: ChatUsage) {
        self.kept = kept
        self.judgedCount = judgedCount
        self.rejectedCount = rejectedCount
        self.judgments = judgments
        self.usage = usage
    }

    /// `gateEnabled == false`（仅调试）：不调裁判，全部候选直接进回答。
    public static func bypass(candidates: [Passage]) -> GateResult {
        GateResult(kept: candidates, judgedCount: candidates.count,
                   rejectedCount: 0, judgments: [], usage: .zero)
    }
}

/// P5.1 §3.2：一次批量 LLM 相关性裁判（借鉴 `autocoder-nano` 的 `doc_filter.py`：yes/no + 0–10 阈值）。
public enum RelevanceGate {
    public static let defaultThreshold = 6
    public static let maxCandidates = 24

    public static func judge(
        question: String,
        candidates: [Passage],
        threshold: Int,
        model: String = DeepSeekClient.Model.flash.rawValue,
        completer: TextCompleter
    ) async throws -> GateResult {
        let pool = Array(candidates.prefix(maxCandidates))
        guard !pool.isEmpty else {
            return GateResult(kept: [], judgedCount: 0, rejectedCount: 0, judgments: [], usage: .zero)
        }

        let baseMessages: [ChatMessage] = [
            ChatMessage(role: .system, content: RAGPrompts.gateSystem),
            ChatMessage(role: .user, content: RAGPrompts.gateUser(question: question, candidates: pool))
        ]
        let options = ChatClient.Options(
            model: model,
            thinking: .off,
            jsonObject: true,
            maxTokens: 800
        )

        var history = baseMessages
        var totalUsage = ChatUsage.zero
        var lastProblem = ""

        for attempt in 0..<2 {
            let reply: ChatReply
            do {
                reply = try await completer.complete(history, options: options)
            } catch {
                throw RAGError.map(error)
            }
            totalUsage = totalUsage + reply.usage

            switch parseJudgments(reply.content, candidateCount: pool.count) {
            case .success(let judgments):
                return build(pool: pool, judgments: judgments, threshold: threshold, usage: totalUsage)
            case .failure(let problem):
                lastProblem = problem.message
                if attempt == 0 {
                    history.append(ChatMessage(role: .assistant, content: reply.content))
                    history.append(ChatMessage(
                        role: .user,
                        content: "上一次输出无法使用：\(problem)。请只返回约定的 JSON，不要解释或附加文字。"
                    ))
                }
            }
        }
        throw RAGError.badOutput("相关性筛选没有返回可校验结果（\(lastProblem)）")
    }

    static func parseJudgments(_ content: String, candidateCount: Int) -> Result<[GateJudgment], RAGParseError> {
        guard let object = RAGJSON.parseObject(content) else {
            return .failure("不是合法 JSON 对象")
        }
        guard let raw = object["judgments"] else {
            return .failure("缺少 judgments 数组")
        }
        guard case .array(let entries) = raw else {
            return .failure("judgments 不是数组")
        }

        var byID: [Int: GateJudgment] = [:]
        var seen = Set<Int>()
        for entry in entries {
            guard case .object(let dict) = entry else { continue }
            guard let id = RAGJSON.int(dict["id"]), (1...candidateCount).contains(id) else { continue }
            guard seen.insert(id).inserted else { continue }          // 重复 id 取第一条
            guard let relevantValue = dict["relevant"], case .bool(let relevant) = relevantValue else {
                continue                                               // relevant 非布尔 → 该条无效
            }
            // score 非整数或越界 → 按 0 分（仍算一条有效判定）
            var score = 0
            if let value = RAGJSON.int(dict["score"]), (0...10).contains(value) { score = value }
            let reason = RAGJSON.string(dict["reason"])
            byID[id] = GateJudgment(candidateIndex: id, relevant: relevant, score: score, reason: reason)
        }
        guard !byID.isEmpty else {
            return .failure("没有有效的相关性判定")
        }
        return .success(byID.keys.sorted().compactMap { byID[$0] })
    }

    private static func build(pool: [Passage], judgments: [GateJudgment],
                              threshold: Int, usage: ChatUsage) -> GateResult {
        let passed = judgments
            .filter { $0.relevant && $0.score >= threshold }
            .sorted { lhs, rhs in
                if lhs.score != rhs.score { return lhs.score > rhs.score }
                return lhs.candidateIndex < rhs.candidateIndex
            }
        let kept = passed.map { pool[$0.candidateIndex - 1] }
        return GateResult(
            kept: kept,
            judgedCount: pool.count,
            rejectedCount: pool.count - kept.count,
            judgments: judgments,
            usage: usage
        )
    }
}
