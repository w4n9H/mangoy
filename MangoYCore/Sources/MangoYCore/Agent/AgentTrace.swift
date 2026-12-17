import Foundation

/// 一轮的结局（P3 §3）：右栏的轮尾标和"异常态清晰"全靠它，不靠猜 entries。
public enum TurnOutcome: String, Hashable, Codable, Sendable {
    case done
    case asked
    case overBudget
    case failed
    case cancelled
    case interrupted

    /// 轮尾标文案；`done` 不挂标（好轮次不需要盖章）
    public var label: String? {
        switch self {
        case .done: return nil
        case .asked: return "问到一半"
        case .overBudget: return "到上限"
        case .failed: return "失败"
        case .cancelled: return "已取消"
        case .interrupted: return "异常退出"
        }
    }
}

/// 右栏 Agent 轨迹的一条（P2a UI 改版）：**思考 / 工具调用 / 输出**，按发生顺序追加。
///
/// 不再有"阶段条"：⓪–⑤ 的固定步骤是流水线的形状，不是用户想看的；
/// 用户要看的是"它想了什么、调了什么、干了什么、最后说了什么"。
public struct TraceEntry: Identifiable, Hashable, Codable, Sendable {
    public enum Kind: String, Hashable, Codable, Sendable {
        case input
        case thinking
        case tool
        case output
    }

    public enum Status: String, Hashable, Codable, Sendable {
        case running
        case ok
        case failed
    }

    public let id: UUID
    public var kind: Kind
    /// thinking = "思考过程"；tool = 工具名（`web_search` / `canvas.update_text`）；output = "output"
    public var title: String
    /// 折叠时显示的一行：tool 的参数摘要，output 的正文
    public var summary: String
    /// 展开后看：thinking 的全文、tool 的结果或错误
    public var detail: String
    public var status: Status
    public var seconds: TimeInterval?

    public init(id: UUID = UUID(), kind: Kind, title: String, summary: String = "",
                detail: String = "", status: Status = .ok, seconds: TimeInterval? = nil) {
        self.id = id
        self.kind = kind
        self.title = title
        self.summary = summary
        self.detail = detail
        self.status = status
        self.seconds = seconds
    }

    public static func thinking(_ text: String, status: Status = .ok, seconds: TimeInterval? = nil) -> TraceEntry {
        TraceEntry(kind: .thinking, title: "思考过程", detail: text, status: status, seconds: seconds)
    }

    public static func tool(_ name: String, summary: String = "", detail: String = "",
                            status: Status = .running, seconds: TimeInterval? = nil) -> TraceEntry {
        TraceEntry(kind: .tool, title: name, summary: summary, detail: detail, status: status, seconds: seconds)
    }

    public static func output(_ text: String, failed: Bool = false) -> TraceEntry {
        TraceEntry(kind: .output, title: "output", summary: text, status: failed ? .failed : .ok)
    }

    /// 用户那一句输入（每次运行的第一条 —— 回看历史时才知道这轮在改什么）
    public static func input(_ text: String) -> TraceEntry {
        TraceEntry(kind: .input, title: "输入", summary: text)
    }

    /// 右对齐的耗时："392ms" / "1.2s"（截图里的写法）
    public var durationText: String? {
        guard let seconds else { return nil }
        if seconds < 1 { return "\(Int((seconds * 1000).rounded()))ms" }
        return String(format: "%.1fs", seconds)
    }

    public var isExpandable: Bool { !detail.isEmpty && kind != .output && kind != .input }
}

/// 工具调用怎么显示成「名字 + 一行参数」：折叠着也能看懂它要干什么。
public enum TraceFormatter {
    public static func toolName(_ tool: LoopTool) -> String {
        switch tool {
        case .canvas: return "canvas"
        case .createCanvas: return "create_canvas"
        case .read: return "read"
        case .ls: return "ls"
        case .grep: return "grep"
        case .search: return "web_search"
        case .fetch: return "web_fetch"
        case .ask: return "ask"
        case .done: return "done"
        }
    }

    public static func callName(_ call: ToolCall) -> String {
        guard call.tool == .canvas else { return toolName(call.tool) }
        let type = call["type"]?.stringValue ?? "canvas"
        return "canvas.\(type)"
    }

    /// 右栏窄行只放得下「工具名 + 状态 + 耗时」：工具名用中文短名，没登记的原样返回。
    public static func displayName(_ title: String) -> String {
        switch title {
        case "web_search": return "搜索网页"
        case "web_fetch": return "读取网页"
        case "read": return "读取文件"
        case "ls": return "列出文件"
        case "grep": return "搜索文件"
        case "create_canvas": return "新建画布"
        case "canvas": return "写入画布"
        case "canvas.get": return "查看画布"
        case "canvas.update_text": return "修改文字"
        case "canvas.rename_block": return "重命名块"
        case "canvas.set_style": return "调整样式"
        case "canvas.add_block": return "添加块"
        case "canvas.delete_block": return "删除块"
        case "canvas.add_relation": return "添加关系"
        case "canvas.remove_relation": return "删除关系"
        case "ask": return "向你确认"
        case "done": return "收尾"
        case "parse": return "参数解析"
        default: return title
        }
    }

    public static func callSummary(_ call: ToolCall) -> String {
        func text(_ key: String) -> String? { call[key]?.stringValue }
        switch call.tool {
        case .canvas:
            switch text("type") ?? "" {
            case "update_text":
                let n = text("text")?.count ?? 0
                return "\(text("block") ?? "?") · \(n) 字"
            case "rename_block":
                if call["title"]?.isNull == true { return "\(text("block") ?? "?") · 清空标题" }
                return "\(text("block") ?? "?") → 「\(text("title") ?? "")」"
            case "set_style":
                let parts = ["shape", "tint", "font_scale", "align"].compactMap { key -> String? in
                    guard let value = text(key) else { return nil }
                    return "\(key)=\(value)"
                }
                return ([text("block") ?? "?"] + parts).joined(separator: " · ")
            case "add_block":
                let after = text("after").map { "after \($0)" } ?? "末尾"
                let title = text("title").map { "「\($0)」" } ?? ""
                let n = text("text")?.count ?? 0
                return "\(after) · \(text("kind") ?? "text") \(title) · \(n) 字"
            case "delete_block":
                return text("block") ?? "?"
            case "add_relation", "remove_relation":
                let verb = text("type") == "add_relation" ? "加" : "删"
                return "\(verb) \(text("from") ?? "?")→\(text("to") ?? "?") · \(text("label") ?? "?")"
            case "get":
                return text("block") ?? "?"
            case "done":
                return text("summary") ?? ""
            default:
                return ""
            }
        case .createCanvas:
            let title = text("title").map { "「\($0)」" } ?? ""
            let sections = call["sections"]?.arrayValue?.count ?? 0
            let relations = call["relations"]?.arrayValue?.count ?? 0
            return "\(title) · \(sections) 块 · \(relations) 关系"
        case .read:
            let path = text("path") ?? ""
            if let offset = call["offset"]?.intValue {
                return "\(path) · 从第 \(offset) 行起"
            }
            return path
        case .ls:
            let path = text("path") ?? "~"
            if let pattern = text("pattern"), !pattern.isEmpty { return "\(path) · \(pattern)" }
            return path
        case .grep:
            return "「\(text("pattern") ?? "")」 in \(text("path") ?? "~")"
        case .search:
            return text("query") ?? ""
        case .fetch:
            return text("url") ?? ""
        case .ask:
            return text("question") ?? ""
        case .done:
            return text("summary") ?? ""
        }
    }
}
