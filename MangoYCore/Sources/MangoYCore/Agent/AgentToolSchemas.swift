import Foundation

/// 工具定义（官方 DeepSeek API `tools` 字段）：名字、说明、参数 JSON Schema。
///
/// **唯一事实来源**：模型从请求里拿到 schema，不再靠 system prompt 手写工具清单；
/// 枚举值直接从本地类型 `allCases` 生成，避免和 `CanvasDraftValidator` / `CanvasOpValidator` 漂移。
public enum AgentToolSchemas {

    /// 顺序与 `LoopTool.allCases` 一致。
    public static let all: [ToolSchema] = [
        canvas, createCanvas, read, ls, grep, search, fetch, ask, done,
    ]

    // MARK: - 画布

    private static let sectionSchema: JSONValue = .object(object([
        "text": text("Markdown 子集正文：第一行是这块的结论（可写 # 小标题），后面是支撑它的事实/理由/例子/数字。一块只讲一件事。"),
        "shape": choice(values(BlockShape.self), "外观：card 卡片 / note 便签 / quote 引语 / pill 胶囊 / code 代码"),
        "tint": choice(values(BlockTint.self), "配色：plain / sand / sage / rose / sky / violet / graphite（整张 3–4 种就够）"),
        "role": choice(values(DraftRole.self), "lead 整张最核心的结论（第一块）；claim 结论；citation 出处；detail 细节；point 普通要点"),
    ], required: ["text", "shape", "tint", "role"]))

    private static let relationSchema: JSONValue = .object(object([
        "from": integer("起点块在 sections 里的下标（从 0 开始）"),
        "to": integer("终点块在 sections 里的下标（从 0 开始）"),
        "label": choice(values(RelationLabel.self), "supports 支撑 / cites 引用 / contrasts 对比 / extends 延伸"),
    ], required: ["from", "to", "label"]))

    static let createCanvas = ToolSchema(
        name: LoopTool.createCanvas.rawValue,
        description: "当前没有画布、或当前画布还是空的时候，一次性写出一整张知识画布（有空的当前画布就写进它并改成这个标题，没有才新建一张）；当前画布已经有块时不能用（改用 canvas 改它）。块数、关系数、每块长短全由内容决定：简单内容 3–5 块，内容复杂 10–20 块都行；不凑数、也不压缩。坐标/尺寸不要给，由应用排版。",
        parameters: object([
            "title": text("≤40 字的画布名"),
            "tags": textList("≤4 个标签，每个 ≤12 字"),
            "sections": .object([
                "type": .string("array"),
                "items": sectionSchema,
                "description": .string("按读者理解顺序排的块；第一块 role=lead；sections 的下标就是 relations 用的下标"),
            ]),
            "relations": .object([
                "type": .string("array"),
                "items": relationSchema,
                "description": .string("块之间的关系；只连真有关系的，没有就给空数组 []；不要自环或重复"),
            ]),
        ], required: ["title", "tags", "sections", "relations"]))

    static let canvas = ToolSchema(
        name: LoopTool.canvas.rawValue,
        description: "改当前画布：按 type 取块 / 改正文 / 改标题 / 改样式 / 加块 / 删块 / 加关系 / 删关系。块用摘要里的 bN 指代（跨轮稳定），只写本工具列出的字段，坐标/尺寸不写（会被拒 unknown_field）。",
        parameters: object([
            "type": choice(["get", "update_text", "rename_block", "set_style", "add_block",
                            "delete_block", "add_relation", "remove_relation", "done"],
                           "动作"),
            "block": text("get / update_text / rename_block / set_style / delete_block 的目标块，如 b3"),
            "text": text("update_text 或 add_block 的正文"),
            "title": nullableText("rename_block / add_block 的标题；null 表示清空或没有标题"),
            "shape": choice(values(BlockShape.self), "set_style：外观"),
            "tint": choice(values(BlockTint.self), "set_style：配色"),
            "font_scale": choice(values(FontScale.self), "set_style：字号"),
            "align": choice(values(BlockAlign.self), "set_style：对齐"),
            "after": nullableText("add_block 的锚点 bN（插在它同列下方）；null 表示接在末尾"),
            "kind": choice([BlockKind.text.rawValue, BlockKind.webSummary.rawValue, BlockKind.docSummary.rawValue],
                           "add_block：块类型"),
            "source": sourceSchema,
            "from": text("add_relation / remove_relation 的起点 bN"),
            "to": text("add_relation / remove_relation 的终点 bN"),
            "label": choice(values(RelationLabel.self), "关系标签：supports 支撑 / cites 引用 / contrasts 对比 / extends 延伸"),
            "summary": text("type=done 时的一句话总结：改了什么"),
        ], required: ["type"]))

    private static let sourceSchema: JSONValue = .object([
        "type": .array([.string("object"), .string("null")]),
        "description": .string("add_block 的来源：网页写 {\"url\":\"https://…\"}，本地文件写 {\"path\":\"…\"}；没有来源就显式写 null"),
        "properties": .object([
            "url": text("公开的 http(s) 链接"),
            "path": text("用户给过的本地文本文件路径"),
        ]),
        "additionalProperties": .bool(false),
    ])

    // MARK: - 检索 / 本地 / 交互

    static let fetch = ToolSchema(
        name: LoopTool.fetch.rawValue,
        description: "打开一个公开网页，返回标题和 Markdown 正文。用户给了 URL 时先调它；读不到、或原文不够支撑时再 search，别反过来。",
        parameters: object([
            "url": text("要读的公开 http(s) 链接"),
        ], required: ["url"]))

    static let search = ToolSchema(
        name: LoopTool.search.rawValue,
        description: "网页搜索，返回标题、链接、摘要。用于补充原文之外的信息或用户只给了话题时；不要用它替代 fetch 用户给的链接。",
        parameters: object([
            "query": text("检索词（中文/英文都可以）"),
            "count": integer("返回条数，1–8，默认 5"),
        ], required: ["query"]))

    static let read = ToolSchema(
        name: LoopTool.read.rawValue,
        description: "读用户给过的本地文本文件（.md / .markdown / .txt，只能读授权位置及其子目录）。",
        parameters: object([
            "path": text("文件路径：绝对路径或相对 ~ 的路径"),
            "offset": integer("从第几行开始，1 起，默认 1"),
            "limit": integer("最多读几行，默认 400"),
        ], required: ["path"]))

    static let ls = ToolSchema(
        name: LoopTool.ls.rawValue,
        description: "列目录一层（名字、类型、大小；只列用户给过的位置或其子目录）。",
        parameters: object([
            "path": text("目录路径"),
            "pattern": text("文件名通配或子串，如 *.md"),
        ], required: ["path"]))

    static let grep = ToolSchema(
        name: LoopTool.grep.rawValue,
        description: "在目录或文件里的 .md/.txt 中搜关键词，返回命中行。",
        parameters: object([
            "path": text("目录或文件路径"),
            "pattern": text("要找的关键词（不支持正则）"),
            "ignore_case": boolean("是否忽略大小写，默认 false"),
        ], required: ["path", "pattern"]))

    static let ask = ToolSchema(
        name: LoopTool.ask.rawValue,
        description: "不确定用户指的是哪一块、或要做什么时，问一句并给 2–3 个候选；不要猜。",
        parameters: object([
            "question": text("要确认的问题"),
            "candidates": textList("候选块或选项，如 [\"b2\",\"b3\"]"),
        ], required: ["question"]))

    static let done = ToolSchema(
        name: LoopTool.done.rawValue,
        description: "这一轮结束：一句话说清你做了什么或答了什么。",
        parameters: object([
            "summary": text("一句话总结"),
        ], required: ["summary"]))

    // MARK: - JSON Schema 小工具

    private static func object(_ properties: [String: JSONValue],
                               required: [String] = []) -> [String: JSONValue] {
        var dict: [String: JSONValue] = [
            "type": .string("object"),
            "properties": .object(properties),
            "additionalProperties": .bool(false),
        ]
        if !required.isEmpty {
            dict["required"] = .array(required.map { .string($0) })
        }
        return dict
    }

    private static func values<T: RawRepresentable & CaseIterable>(_ type: T.Type) -> [String]
    where T.RawValue == String {
        T.allCases.map(\.rawValue)
    }

    private static func text(_ description: String? = nil) -> JSONValue {
        var dict: [String: JSONValue] = ["type": .string("string")]
        if let description { dict["description"] = .string(description) }
        return .object(dict)
    }

    private static func nullableText(_ description: String) -> JSONValue {
        .object([
            "type": .array([.string("string"), .string("null")]),
            "description": .string(description),
        ])
    }

    private static func integer(_ description: String) -> JSONValue {
        .object(["type": .string("integer"), "description": .string(description)])
    }

    private static func boolean(_ description: String) -> JSONValue {
        .object(["type": .string("boolean"), "description": .string(description)])
    }

    private static func textList(_ description: String) -> JSONValue {
        .object([
            "type": .string("array"),
            "items": .object(["type": .string("string")]),
            "description": .string(description),
        ])
    }

    private static func choice(_ options: [String], _ description: String) -> JSONValue {
        .object([
            "type": .string("string"),
            "enum": .array(options.map { .string($0) }),
            "description": .string(description),
        ])
    }
}
