import Foundation

/// 模型那一版"语义 JSON"（P2 §4.2）：分区 + 文本 + 外观 + 关系**下标**。
///
/// **没有一个坐标** —— 排版在 App 侧（§3.4），模型给的 x/y 必错（P1 实测：声明 210pt 的块实测 155pt）。
/// `Codable` 只给"一次一个错"，不进这里：要的是 §4.2 的**错误清单**（一次修复把整张清单带回去）。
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

    public static let maxTitleChars = 40
    public static let maxTags = 4
    public static let maxTagChars = 12
    /// 一块的正文上限：**200 字**。一块 = 一个论断说透（一句结论 + 两到四句支撑）。
    /// 2026-12-14 定：画布要的是**精简**，不是"把 1200 字切成三块还是 1200 字"。
    public static let maxSectionChars = 200
    /// 整张画布正文的总预算：**2000 字**。单块都不超也可能整体啰嗦（9 块 × 190 字）。
    public static let maxBodyChars = 2000
    /// 降级路径自己的切块粒度：降级**不提炼**，只有原文，所以放宽到 400 且不跟着上面那条收紧
    /// （跟到 120 会把 5000 字素材切成 40 多块）。
    public static let fallbackSectionChars = 400
    public static let minSections = 4
    public static let maxSections = 12
}

/// 排版优先级（§4.4）：`lead` 永远第一块且跨列，`citation` 固定 `code/graphite/small`。
public enum DraftRole: String, Hashable, Sendable, CaseIterable {
    case lead
    case point
    case detail
    case claim
    case citation
}

// MARK: - 降级产物

extension CanvasDraft {
    /// 结构没成时的降级产物（§4.2）：**按段切成 4–6 块纯文本、零关系**，不造假边、不造标题。
    ///
    /// 素材撑不出 4 段就返回更少的块 —— 宁可块少，不把一句话劈成四块冒充结构。
    public static func fallback(materials: [String], title: String? = nil, tags: [String] = []) -> CanvasDraft {
        let joined = materials
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n\n")

        var units = joined.components(separatedBy: "\n\n")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        if units.count < minSections {
            // 只有换行没有空行（粘进来的普通长文）时按行兜底
            let lines = joined.components(separatedBy: "\n")
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            if lines.count > units.count { units = lines }
        }

        let name = (title?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 }
            ?? units.first.map { String($0.prefix(maxTitleChars)) }
            ?? "整理结果"

        guard !units.isEmpty else {
            return CanvasDraft(title: name,
                               tags: Array(tags.prefix(maxTags)),
                               sections: [Section(text: "（没有可用的原文，这次没能生成结构）", role: .lead)])
        }

        let count = min(6, units.count)
        let size = (units.count + count - 1) / count
        var sections: [Section] = []
        var index = 0
        while index < units.count {
            let slice = units[index..<min(index + size, units.count)]
            let text = slice.joined(separator: "\n\n")
            // 降级块按**自己的**粒度切（400），不跟模型产物那条 120 走：降级没有提炼能力，
            // 只有原文，切太碎等于把一篇文拆成四十张卡
            for chunk in chunked(text, limit: fallbackSectionChars) {
                sections.append(Section(text: chunk, role: .point))
            }
            index += size
        }
        return CanvasDraft(title: name, tags: Array(tags.prefix(maxTags)), sections: sections, relations: [])
    }

    /// 先按空行分，再按字数硬切：顺序不变、丢的只有空白。
    /// 块数因此可能超过 6（原文越长块越多）—— 宁可多一块，不把话切掉。
    static func chunked(_ text: String, limit: Int) -> [String] {
        guard limit > 0 else { return [text] }
        var out: [String] = []
        var pending = ""
        func flush() {
            let trimmed = pending.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { out.append(trimmed) }
            pending = ""
        }
        for paragraph in text.components(separatedBy: "\n\n") {
            let candidate = pending.isEmpty ? paragraph : pending + "\n\n" + paragraph
            if candidate.count <= limit {
                pending = candidate
                continue
            }
            flush()
            var rest = Substring(paragraph)
            while rest.count > limit {
                let cut = rest.index(rest.startIndex, offsetBy: limit)
                let head = String(rest[..<cut]).trimmingCharacters(in: .whitespacesAndNewlines)
                if !head.isEmpty { out.append(head) }
                rest = rest[cut...]
            }
            pending = String(rest)
        }
        flush()
        return out
    }
}
