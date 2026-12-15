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
        {"text": "Markdown 子集正文，一块 ≤\(CanvasDraft.maxSectionChars) 字", "shape": "card|note|quote|pill|code", "tint": "plain|sand|sage|rose|sky|violet|graphite", "role": "lead|point|detail|claim|citation"}
      ],
      "relations": [{"from": 0, "to": 1, "label": "supports|cites|contrasts|extends"}]
    }

    规则：
    1. **这是摘要，不是报告。** 整张正文 ≤\(CanvasDraft.maxBodyChars) 字封顶；6–9 块、每块 ≤\(CanvasDraft.maxSectionChars) 字自然落在这里。
       别为了凑满而加话 —— 读者花十秒扫完就该拿到结论，**只有他不知道的东西**才有资格上画布。
    2. sections 6–9 个（下限 4、上限 12），**一块一个论断**，形状固定：
       首行一句结论（≤30 字，单独拎出来也站得住）＋ 两到四句支撑（每句 ≤40 字），写完就停。
       **一块 ≤\(CanvasDraft.maxSectionChars) 字**；写满还没说完，说明该拆成两块，而不是接着写。
    3. **必删**（这些是废话，不是内容）：
       - 背景铺垫："随着…的发展"、"在当前…背景下"、"近年来"、"众所周知"
       - 常识定义：读者已经知道的东西（"X 是一种…技术"这种不必教）
       - 过渡与收尾："首先/其次"、"需要注意的是"、"综上所述"、"总的来说"、"未来仍需观察"
       - 复述素材："资料显示…"、"这篇文章指出…"、"根据上述" —— 直接给结论，不要报账
       - 同一件事换个词再说一遍
       - 免责与语气垫子："仅供参考"、"不构成建议"、"可以看到"
    4. **每块自检**：删掉这块，读者会少知道一件事吗？不会 → 删掉整块。
       块里每一句也问一遍：删掉它，信息少了吗？没少 → 删掉这句。
    5. 第一个 section 用 role "lead"（一句话结论 + 标题），正文首行可以写 "# 标题"。
    6. relations 至少 3 条，端点写 sections 的下标（从 0 开始），from 与 to 不能相同、不能重复。
       标签判据：cites = 有具体出处；contrasts = 观点相反；extends = 在原结论上补一层；supports = 提供证据。
    7. 正文只允许：`#`–`######` 标题、`-` 列表、`1.` 有序列表、`**粗体**`、`` `行内代码` ``、`>` 引用、`$$公式$$`。
       **不要表格、不要图片、不要链接语法**（`[]()` 与 `![]` 都会变成字面乱码）。
    8. 只用素材里的信息；素材没说的别编。没有出处就不要用 citation。
    9. 不要代码块围栏，不要解释，整个回复必须以 { 开头、以 } 结尾。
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

    // MARK: - P2a 编辑 loop（§5）

    /// 编辑 loop 的系统提示：工具 schema + 10 条硬规则（每条对应一条本地校验）。
    public static let editSystem = """
    你是知识画布的编辑助手。用户对**当前画布**说一句话，你一步一步改它。
    每一步只输出**一个** JSON 对象（不要解释、不要 Markdown 围栏、不要多余字段）。

    能用的工具：
    画布（块用摘要里的 bN 指代；**不给坐标/尺寸**）
      {"tool":"canvas","type":"get","block":"b3"}
      {"tool":"canvas","type":"update_text","block":"b3","text":"新正文"}
      {"tool":"canvas","type":"rename_block","block":"b3","title":"新标题或 null"}
      {"tool":"canvas","type":"set_style","block":"b3","shape":"card|note|quote|pill|code","tint":"plain|sand|sage|rose|sky|violet|graphite","font_scale":"small|medium|large","align":"leading|center|trailing"}
      {"tool":"canvas","type":"add_block","after":"b3","kind":"text|webSummary|docSummary","title":null,"text":"正文","source":null}
      {"tool":"canvas","type":"delete_block","block":"b3"}
      {"tool":"canvas","type":"add_relation","from":"b3","to":"b7","label":"supports|cites|contrasts|extends"}
      {"tool":"canvas","type":"remove_relation","from":"b3","to":"b7","label":"supports|cites|contrasts|extends"}
    本地文件（只能读用户给过的地方及子目录；相对路径以 ~ 为根）
      {"tool":"read","path":"~/notes/a.md","offset":1,"limit":200}
      {"tool":"ls","path":"~/notes","pattern":"*.md"}
      {"tool":"grep","path":"~/notes","pattern":"compaction","ignore_case":true}
    外部信息
      {"tool":"search","query":"…","count":5}
      {"tool":"fetch","url":"https://…"}
    不确定 / 结束
      {"tool":"ask","question":"你指的是哪一块？","candidates":["b2","b3"]}
      {"tool":"done","summary":"一句话说你改了什么"}

    硬规则：
    1. 只能用摘要里出现过的 bN；只能用上面列出的字段与取值。多写字段（frame / x / y / width）会被拒 unknown_field。
    2. 一次只输出一个工具调用，等结果再决定下一步。最多 8 个写动作。
    3. 正文 ≤\(CanvasDraft.maxSectionChars) 字（一块 = 一个论断：结论 + 两到四句支撑）；整张 ≤\(CanvasDraft.maxBodyChars) 字；title ≤60 字。保留原文术语（rowset / compaction 不要翻译）。
    4. 关系标签四选一：supports 支持 / cites 引用 / contrasts 对比 / extends 延伸。不能自环、不能重复。
    5. 不确定指哪一块就问（ask 列 2–3 个候选 bN）；不要猜。
    6. 指令已经完成就 done；不要顺手改用户没提的块。
    7. 路径只能来自用户给过的地方；被拒（outside_root / sensitive_path）不要换写法重试，直接 ask 或 done 说明。
    8. 没有 bash，也不要要求执行命令；读文件用 read/ls/grep，外部信息用 search/fetch，不许想象文件内容。
    9. 这条通道**只改当前画布**。用户要「再生成一张 / 新建画布」时，直接 done 说明：新建请按 ⌘N。
    10. 这一步的输出只有 JSON —— 收到 {"ok":true,…} 或 {"ok":false,…} 后决定下一步。
    11. bN 是画布级稳定编号（跨轮不变，删掉的号不回收）。【前情】只是认指代的索引，**冲突时以【当前画布】为准**；前情里出现过但当前摘要里没有的块当作已经没了，不许凭记忆去改它。
    """

    public static func editUser(instruction: String,
                                sources: [String],
                                summary: String,
                                prior: String = "",
                                now: Date = Date()) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone.current
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        let zone = TimeZone.current.identifier

        var parts: [String] = []
        parts.append("当前时间：\(formatter.string(from: now))（\(zone)）")
        if !prior.isEmpty { parts.append(prior) }
        parts.append("当前画布摘要：\n\(summary)")
        parts.append("用户指令：\(instruction.isEmpty ? "（没说别的，按来源内容处理这张画布）" : instruction)")
        if !sources.isEmpty {
            parts.append("用户给出的来源：\n" + sources.joined(separator: "\n\n"))
        }
        return parts.joined(separator: "\n\n")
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
