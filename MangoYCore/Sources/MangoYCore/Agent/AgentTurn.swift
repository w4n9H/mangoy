import Foundation

/// 右栏按「对话轮」分组（2026-12-15）：一轮 = 用户那句 + Agent 的思考/工具调用 + output。
///
/// `displayEntries` 是平铺的时间线；右栏是窄化版对话区，得先按轮切回「你一句、它一段」。
public struct AgentTurn: Identifiable, Hashable, Sendable {
    /// 有 input 时就是那条 input 的 id（追写 steps 时不换身份，列表不重绘整轮）
    public let id: UUID
    public var input: TraceEntry?
    /// 思考过程与工具调用，按发生顺序；折叠行
    public var steps: [TraceEntry]
    /// output 正文；正常一轮一条，错误 + 结论并存时会有多条
    public var outputs: [TraceEntry]
    /// 结局（P3 §6.4）；进行中的轮次为 nil
    public var outcome: TurnOutcome?
    /// 这一轮写画布的那条 ChangeSet（P3 §5：右栏「撤销本轮」靠它）
    public var changeSetID: UUID?
    public var durationSeconds: Double?
    public var startedAt: Date?

    public init(id: UUID, input: TraceEntry? = nil, steps: [TraceEntry] = [], outputs: [TraceEntry] = [],
                outcome: TurnOutcome? = nil, changeSetID: UUID? = nil,
                durationSeconds: Double? = nil, startedAt: Date? = nil) {
        self.id = id
        self.input = input
        self.steps = steps
        self.outputs = outputs
        self.outcome = outcome
        self.changeSetID = changeSetID
        self.durationSeconds = durationSeconds
        self.startedAt = startedAt
    }

    /// 有一条还在跑（思考本身不单独算：它跑在工具前，界面靠 `status == .running` 的步骤转圈）
    public var isRunning: Bool {
        steps.contains { $0.status == .running } || outputs.contains { $0.status == .running }
    }

    /// 「N 个动作」（P3 §5）：数画布写工具（`canvas.*` 去掉只读的 get；新建画布的落块行叫 `canvas`）
    public var actionCount: Int {
        steps.filter { entry in
            guard entry.kind == .tool else { return false }
            return entry.title == "canvas" || (entry.title.hasPrefix("canvas.") && entry.title != "canvas.get")
        }.count
    }

    /// 日志里的一轮（带结局 / ChangeSet）→ 右栏的轮。
    /// id 用 `run.id`（= TurnID），列表身份跨轮稳定。
    public static func from(run: TraceRun) -> AgentTurn {
        var input: TraceEntry?
        var steps: [TraceEntry] = []
        var outputs: [TraceEntry] = []
        for entry in run.entries {
            switch entry.kind {
            case .input:
                if input == nil { input = entry }
            case .output:
                outputs.append(entry)
            case .thinking, .tool:
                steps.append(entry)
            }
        }
        return AgentTurn(id: run.id, input: input, steps: steps, outputs: outputs,
                         outcome: run.outcome, changeSetID: run.changeSetID,
                         durationSeconds: run.seconds, startedAt: run.startedAt)
    }

    /// 平铺轨迹 → 轮次。input 开新一轮；input 之前的（理论上没有）归到一条无 input 的轮里，不丢。
    public static func turns(from entries: [TraceEntry]) -> [AgentTurn] {
        var turns: [AgentTurn] = []
        for entry in entries {
            if entry.kind == .input {
                turns.append(AgentTurn(id: entry.id, input: entry))
                continue
            }
            if turns.isEmpty {
                turns.append(AgentTurn(id: entry.id))
            }
            if entry.kind == .output {
                turns[turns.count - 1].outputs.append(entry)
            } else {
                turns[turns.count - 1].steps.append(entry)
            }
        }
        return turns
    }
}
