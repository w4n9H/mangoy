import Foundation

/// 两次模型调用的提示词与"素材怎么拼"（§3.2 ①②③④）。**纯函数、可单测**，不含网络。
///
/// 只做两件事：① 规划 query（thinking off，输出 `{"queries":[…]}`）；④ 写画布 JSON（thinking on）。
/// 中间 ②③ 是 App 自己调 Search / Fetch，不经过模型 —— 所以提示词里**没有工具定义**，
/// 也就不存在"每轮都要把 reasoning_content 传回"那条硬契约（§3.2 理由 2）。
public enum AgentPrompts {

    public static let planningSystem = """
    你是检索规划器。根据用户给的输入，给出 2–3 条**中文检索词**，用来搜到能支撑一张知识画布的资料。
    只输出 JSON，形如 {"queries":["…","…"]}，不要解释、不要 Markdown、不要多余字段。
    """

    public static func planningUser(input: String, hint: String?) -> String {
        var text = "输入：\n\(input)"
        if let hint, !hint.isEmpty { text += "\n\n补充线索：\(hint)" }
        return text
    }

    /// 成稿那次调用的系统提示：schema 与硬规则都在这里（§4.2 / §4.5）。
    public static let draftSystem = """
    你把给定素材整理成一张知识画布的**语义 JSON**。不要输出坐标、尺寸、像素 —— 排版由应用完成。

    只输出一个 JSON 对象，键名与取值严格按下面这些：
    {
      "title": "≤40 字的画布名",
      "tags": ["≤4 个，各 ≤12 字"],
      "sections": [
        {"text": "Markdown 子集正文，≤1200 字", "shape": "card|note|quote|pill|code", "tint": "plain|sand|sage|rose|sky|violet|graphite", "role": "lead|point|detail|claim|citation"}
      ],
      "relations": [{"from": 0, "to": 1, "label": "supports|cites|contrasts|extends"}]
    }

    规则：
    1. sections 6–9 个（下限 4、上限 12）。**同类条目合块**，一块只讲一件事，别一句一块。
    2. 第一个 section 用 role "lead"（一句话结论 + 标题），正文首行可以写 "# 标题"。
    3. relations 至少 3 条，端点写 sections 的下标（从 0 开始），from 与 to 不能相同、不能重复。
       标签判据：cites = 有具体出处；contrasts = 观点相反；extends = 在原结论上补一层；supports = 提供证据。
    4. 正文只允许：`#`–`######` 标题、`-` 列表、`1.` 有序列表、`**粗体**`、`` `行内代码` ``、`>` 引用、`$$公式$$`。
       **不要表格、不要图片、不要链接语法**（`[]()` 与 `![]` 都会变成字面乱码）。
    5. 只用素材里的信息；素材没说的别编。没有出处就不要用 citation。
    6. 不要代码块围栏，不要解释，整个回复必须以 { 开头、以 } 结尾。
    """

    /// 素材按"来源 n + 标题 + URL + 正文"拼。每页截断，总预算有限 —— 超了模型也只看得见前面。
    public static func draftUser(request: String, materials: [AgentMaterial]) -> String {
        var parts: [String] = ["用户输入：\(request)", ""]
        if materials.isEmpty {
            parts.append("（这次没有检索到任何素材：直接按你的常识写，但不要编造出处。）")
        } else {
            parts.append("素材（共 \(materials.count) 份）：")
            for (index, material) in materials.enumerated() {
                parts.append(material.render(index: index))
            }
        }
        return parts.joined(separator: "\n")
    }

    /// 修复请求的 user 消息在 `DraftRepairPrompt` 里（§4.2 的错误清单）。
    public static func repairMessages(previousJSON: String, issues: [DraftIssue]) -> [ChatMessage] {
        [
            ChatMessage(role: .system, content: draftSystem),
            ChatMessage(role: .user, content: "上一版 JSON：\n\(previousJSON)"),
            ChatMessage(role: .user, content: DraftRepairPrompt.userMessage(issues: issues)),
        ]
    }

    public static func draftMessages(request: String, materials: [AgentMaterial]) -> [ChatMessage] {
        [
            ChatMessage(role: .system, content: draftSystem),
            ChatMessage(role: .user, content: draftUser(request: request, materials: materials)),
        ]
    }

    public static func planningMessages(input: String, hint: String? = nil) -> [ChatMessage] {
        [
            ChatMessage(role: .system, content: planningSystem),
            ChatMessage(role: .user, content: planningUser(input: input, hint: hint)),
        ]
    }
}

/// 一份要喂给模型的素材（已截断）。
public struct AgentMaterial: Hashable, Sendable {
    public var title: String
    public var url: String?
    public var text: String

    public static let maxChars = 6_000

    public init(title: String, url: String? = nil, text: String) {
        self.title = title
        self.url = url
        self.text = text
    }

    func render(index: Int) -> String {
        let head = url.map { "### 来源 \(index + 1)：\(title)\n\($0)" } ?? "### 来源 \(index + 1)：\(title)"
        let body = text.count > Self.maxChars ? String(text.prefix(Self.maxChars)) + "\n…（后略）" : text
        return head + "\n\n" + body
    }
}

/// 选页规则（§4.3，纯本地、可复现）：先按权威/相关度过滤，再按分数降序去重，取前 3。
public enum PagePicker {
    public static let minAuthority = 3
    public static let minScore = 1.5
    public static let maxPages = 3

    public static func pick(from hits: [SearchHit], limit: Int = maxPages) -> [SearchHit] {
        var seen = Set<String>()
        let filtered = hits.filter { hit in
            (hit.authority ?? 0) >= minAuthority || (hit.score ?? 0) >= minScore
        }
        return filtered
            .enumerated()
            .sorted { lhs, rhs in
                let l = lhs.element.score ?? 0
                let r = rhs.element.score ?? 0
                if l != r { return l > r }
                return lhs.offset < rhs.offset // 同分保持原顺序，别让排序不稳定
            }
            .map(\.element)
            .filter { seen.insert($0.url).inserted }
            .prefix(limit)
            .map { $0 }
    }
}
