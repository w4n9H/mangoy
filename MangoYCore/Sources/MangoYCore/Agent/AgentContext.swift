import Foundation

/// 前情里的一轮（P3 §4.1）：用户说了什么 → 这一轮怎么收场。
public struct PriorTurn: Hashable, Sendable {
    public var input: String
    public var result: String
    public var outcome: TurnOutcome
    /// `outcome == .asked` 时挂起的问题
    public var question: String?

    public init(input: String, result: String, outcome: TurnOutcome, question: String? = nil) {
        self.input = input
        self.result = result
        self.outcome = outcome
        self.question = question
    }
}

/// 跨轮上下文（P3 §4.1）：只给**最近 3 个未撤销的轮**，每行一句，总长 ≤600 字。
/// 当前画布摘要永远权威 —— 前情只是索引，用来认"刚才那块"，不是现状。
public enum AgentContext {
    public static let maxTurns = 3
    public static let inputLimit = 80
    public static let resultLimit = 80
    public static let questionLimit = 120
    public static let totalLimit = 600

    /// 会话历史 → 前情原料：**已撤销的轮跳过**（用户撤了的改动不能再当现状喂回去）。
    public static func priorTurns(from runs: [TraceRun], undone: (UUID) -> Bool = { _ in false }) -> [PriorTurn] {
        runs.compactMap { run in
            if let cs = run.changeSetID, undone(cs) { return nil }
            let input = run.entries.first(where: { $0.kind == .input })?.summary ?? ""
            let lastOutput = run.entries.last(where: { $0.kind == .output })?.summary ?? ""
            let result: String
            switch run.outcome {
            case .done: result = lastOutput.isEmpty ? "完成了" : lastOutput
            case .asked: result = "先问了一句（等你回答）"
            case .overBudget: result = lastOutput.isEmpty ? "到上限了" : lastOutput
            case .failed: result = lastOutput.isEmpty ? "失败了" : lastOutput
            case .cancelled: result = "已取消（本轮改动已撤回）"
            case .interrupted: result = "上次异常退出（本轮改动已撤回）"
            }
            return PriorTurn(input: input, result: result, outcome: run.outcome, question: run.question)
        }
    }

    public static func priorBlock(turns: [PriorTurn]) -> String {
        let recent = Array(turns.suffix(maxTurns))
        guard !recent.isEmpty else { return "" }
        let header = "【前情】这张画布最近几轮（只是索引，冲突时以【当前画布】为准）"
        var lines: [String] = recent.map { turn in
            "- 你：\(clip(turn.input, inputLimit)) → \(clip(turn.result, resultLimit))"
        }
        if let last = recent.last, last.outcome == .asked,
           let question = last.question, !question.isEmpty {
            lines.append("上一轮你问了：\(clip(question, questionLimit))；用户这句话如果是在回答它，就照此继续")
        }

        // 总长有上限：先扔最早的一行，标题和最近一轮永远保留
        var text = ([header] + lines).joined(separator: "\n")
        while text.count > totalLimit, lines.count > 1 {
            lines.removeFirst()
            text = ([header] + lines).joined(separator: "\n")
        }
        return text
    }

    /// 单行化 + 截断：换行不能把前情撑成多行
    static func clip(_ source: String, _ limit: Int) -> String {
        let collapsed = source.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        guard collapsed.count > limit else { return collapsed }
        return String(collapsed.prefix(limit)) + "…"
    }
}
