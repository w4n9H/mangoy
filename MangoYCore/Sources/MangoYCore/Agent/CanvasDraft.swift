import Foundation

/// 模型那一版"语义 JSON"（P2 §4.2）：分区 + 文本 + 外观 + 关系**下标**。
///
/// **没有一个坐标** —— 排版在 App 侧（§3.4），模型给的 x/y 必错（P1 实测：声明 210pt 的块实测 155pt）。
/// 块数、关系数、每块长短都**不设硬限**：结构由内容决定（system prompt 教判据，本地只校格式/下标）。
public struct CanvasDraft: Hashable, Sendable {
    public struct Section: Hashable, Sendable {
        public var text: String
        public var shape: BlockShape
        public var tint: BlockTint
        /// 只用于排版优先级，**不显示**（§4.2）。
        public var role: DraftRole

        public init(text: String,
                    shape: BlockShape = .card,
                    tint: BlockTint = .plain,
                    role: DraftRole = .point) {
            self.text = text
            self.shape = shape
            self.tint = tint
            self.role = role
        }
    }

    /// 端点按 `sections` 下标（不是 ID）—— 模型只看得见顺序，看不见 P1 的 `BlockID`。
    public struct Edge: Hashable, Sendable {
        public var from: Int
        public var to: Int
        public var label: RelationLabel

        public init(from: Int, to: Int, label: RelationLabel) {
            self.from = from
            self.to = to
            self.label = label
        }
    }

    public var title: String
    public var tags: [String]
    public var sections: [Section]
    public var relations: [Edge]

    public init(title: String, tags: [String] = [], sections: [Section], relations: [Edge] = []) {
        self.title = title
        self.tags = tags
        self.sections = sections
        self.relations = relations
    }

    /// 标题/标签只是显示域宽限制：超了本地 clamp（不重问模型）。
    public static let maxTitleChars = 40
    public static let maxTags = 4
    public static let maxTagChars = 12
}

/// 排版优先级（§4.4）：`lead` 永远第一块且跨列，`citation` 固定 `code/graphite/small`。
public enum DraftRole: String, Hashable, Sendable, CaseIterable {
    case lead
    case point
    case detail
    case claim
    case citation
}
