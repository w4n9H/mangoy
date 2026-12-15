import Foundation

/// P6.3 §5.3：本地使用指标事件（只存本机 `~/.mangoy/metrics/events.jsonl`，不联网）。
///
/// 纪律：只记事件类型与 ID（画布 ID / 会话 ID / 页签 / 来源），**绝不记** query、正文、
/// 来源 URL、口令、Key。`CodingKeys` 显式列出全部落盘字段，新增字段必须同时过 `MetricsTests`
/// 的"序列化无敏感键"断言。
public struct MetricEvent: Codable, Equatable, Sendable, Identifiable {
    public enum Kind: String, Codable, Sendable, CaseIterable {
        /// 底部输入条提交，且真正进入处理（失败/取消也计入分母）
        case inputSubmitted
        /// 一轮 Agent 成功生成（ChangeSet 至少新增一块 / 新建画布）
        case canvasGenerated
        /// 搜索提交或提问提交（一次提交 = 一个 sessionID）
        case searchSubmitted
        /// 点搜索结果、提问引用或「相近内容」跳回块
        case resultOpened
        /// 打开已有画布（左栏 / 搜索 / 提问 / 图谱 / 启动恢复）
        case canvasOpened
        /// 新建画布（手动或 Agent 新建）
        case canvasCreated
    }

    public let id: UUID
    public let at: Date
    public let kind: Kind
    public let canvasID: String?
    public let sessionID: UUID?
    public let tab: String?
    public let source: String?

    public init(id: UUID = UUID(), at: Date = Date(), kind: Kind,
                canvasID: String? = nil, sessionID: UUID? = nil,
                tab: String? = nil, source: String? = nil) {
        self.id = id
        self.at = at
        self.kind = kind
        self.canvasID = canvasID
        self.sessionID = sessionID
        self.tab = tab
        self.source = source
    }

    enum CodingKeys: String, CodingKey {
        case id, at, kind, canvasID, sessionID, tab, source
    }
}

/// 指标派生用的最小外部记录（不落 events.jsonl；由 App 从画布事件流 / AgentTrace 读出后传入）。
public struct MetricHumanEdit: Equatable, Sendable {
    public let canvasID: String
    public let at: Date
    public init(canvasID: String, at: Date) {
        self.canvasID = canvasID
        self.at = at
    }
}

public struct MetricAgentTurn: Equatable, Sendable {
    public let canvasID: String
    public let at: Date
    public let done: Bool
    public init(canvasID: String, at: Date, done: Bool) {
        self.canvasID = canvasID
        self.at = at
        self.done = done
    }
}

public struct MetricUndo: Equatable, Sendable {
    public let canvasID: String
    public let at: Date
    public init(canvasID: String, at: Date) {
        self.canvasID = canvasID
        self.at = at
    }
}
