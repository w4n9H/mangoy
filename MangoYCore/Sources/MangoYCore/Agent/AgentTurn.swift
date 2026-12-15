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

    public init(id: UUID, input: TraceEntry? = nil, steps: [TraceEntry] = [], outputs: [TraceEntry] = []) {
        self.id = id
        self.input = input
        self.steps = steps
        self.outputs = outputs
    }

    /// 有一条还在跑（思考本身不单独算：它跑在工具前，界面靠 `status == .running` 的步骤转圈）
    public var isRunning: Bool {
        steps.contains { $0.status == .running } || outputs.contains { $0.status == .running }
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
