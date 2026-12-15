import Foundation

/// 一条输入条文本拆出来的**三元组**（P2a §2）：作用域 + 来源 + 指令。
///
/// P2.5 的 `AgentInput` 把「作用域 / 来源 / 意图」压成一个四选一 enum，
/// 句子同时含引用和指令就必错（「你分析一下这个网页 http://…」被判成主题，URL 一次都没 fetch）。
/// 这里把三者拆开：来源由本地确定性抽取，指令是挖掉引用后的剩余文本。
public struct ParsedInput: Hashable, Sendable {
    public var scope: InputScope
    public var sources: [InputSource]
    public var instruction: String

    public init(scope: InputScope, sources: [InputSource], instruction: String) {
        self.scope = scope
        self.sources = sources
        self.instruction = instruction
    }

    /// 有没有可执行的指令（来源引用的"整理它"算默认指令，这里只看文本）
    public var hasInstruction: Bool { !instruction.isEmpty }
    public var isEditing: Bool { scope != .new }
}

/// 作用域：新建画布 / 当前画布 / 指定块。**本地判**（`blocks.isEmpty` 即 `new`，否则当前画布）。
public enum InputScope: Hashable, Sendable {
    case new
    case canvas(UUID)
    case block(UUID)
}

/// 来源：用户在这句话里给出的东西。抽不到就是空数组（纯主题 / 纯指令）。
public enum InputSource: Hashable, Sendable {
    case url(String)
    case file(URL)
    /// 用户写了路径但读不到 —— 不能悄悄降级成主题，要在标签上标出来（§2）。
    case missingFile(String)
    case longText(String)

    public var label: String {
        switch self {
        case .url: return "网页"
        case .file: return "文档"
        case .missingFile: return "路径读不到"
        case .longText: return "长文"
        }
    }
}

/// 解析时需要的画布上下文（由界面传进来，解析本身纯函数）。
public struct ParseContext: Hashable, Sendable {
    public var canvas: UUID?
    public var selectedBlock: UUID?

    public init(canvas: UUID? = nil, selectedBlock: UUID? = nil) {
        self.canvas = canvas
        self.selectedBlock = selectedBlock
    }

    public static let empty = ParseContext()
}

public enum InputParser {
    /// 纯函数、确定性。`fileExists` 注入用于测试（不碰真实磁盘）。
    public static func parse(_ raw: String,
                             context: ParseContext = .empty,
                             fileExists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }) -> ParsedInput {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let scope = scope(for: context)

        // 整串就是一段长文：不做引用抽取 —— 把正文里的 URL 挖掉会把文章挖烂
        if looksLikeLongText(trimmed) {
            return ParsedInput(scope: scope, sources: [.longText(trimmed)], instruction: "")
        }

        let ns = trimmed as NSString
        var hits: [(range: NSRange, source: InputSource)] = []

        for match in urlRegex.matches(in: trimmed, range: NSRange(location: 0, length: ns.length)) {
            var range = match.range
            // 尾随的 ASCII 标点不属于 URL（`https://a.com/x.` 的句号）
            while range.length > 0 {
                let tail = ns.substring(with: NSRange(location: range.location + range.length - 1, length: 1))
                guard asciiTrailingPunctuation.contains(tail) else { break }
                range.length -= 1
            }
            guard range.length > 0 else { continue }
            hits.append((range, .url(ns.substring(with: range))))
        }

        for match in pathRegex.matches(in: trimmed, range: NSRange(location: 0, length: ns.length)) {
            // URL 里的 `/a.md` 会被路径正则再匹配一次 —— 落在 URL 区间内的一律跳过
            if hits.contains(where: { NSIntersectionRange($0.range, match.range).length > 0 }) { continue }
            let raw = ns.substring(with: match.range)
            let expanded = (raw as NSString).expandingTildeInPath
            if fileExists(expanded) {
                hits.append((match.range, .file(URL(fileURLWithPath: expanded))))
            } else {
                hits.append((match.range, .missingFile(raw)))
            }
        }

        // 按出现顺序定 sources；区间重叠的只留先命中的
        hits.sort { $0.range.location < $1.range.location }
        var accepted: [(range: NSRange, source: InputSource)] = []
        for hit in hits where !accepted.contains(where: { NSIntersectionRange($0.range, hit.range).length > 0 }) {
            accepted.append(hit)
        }

        // 从后往前挖，避免前面的删除让后面的 range 位移
        let rest = NSMutableString(string: trimmed)
        for hit in accepted.reversed() {
            rest.replaceCharacters(in: hit.range, with: "")
        }
        return ParsedInput(scope: scope,
                           sources: accepted.map(\.source),
                           instruction: normalized(rest as String))
    }

    // MARK: - 正则

    /// 只认 ASCII 的 URL 字符 —— 中文标点、汉字、中文括号自动在边界截断。
    private static let urlRegex = try! NSRegularExpression(
        pattern: #"https?://[A-Za-z0-9\-._~:/?#\[\]@!$&'()*+,;=%]+"#)

    /// 路径必须带 .md / .markdown / .txt 后缀；`~` 或 `/` 开头。
    private static let pathRegex = try! NSRegularExpression(
        pattern: #"(?:~|/)[^\s，。；、）】"'<>()（）]+\.(?:md|markdown|txt)"#,
        options: [.caseInsensitive])

    private static let asciiTrailingPunctuation = Set(".,;:!?)]'\"")
    private static let edgePunctuation = Set("，。；、,.;:!?）】)」』\"'")

    /// 挖掉引用后的剩余文本：连续空白压成一个空格，首尾的标点不留在指令两头。
    static func normalized(_ text: String) -> String {
        let collapsed = text.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        var out = Substring(collapsed)
        while let first = out.first, edgePunctuation.contains(String(first)) { out = out.dropFirst() }
        while let last = out.last, edgePunctuation.contains(String(last)) { out = out.dropLast() }
        return String(out).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func scope(for context: ParseContext) -> InputScope {
        if let block = context.selectedBlock { return .block(block) }
        if let canvas = context.canvas { return .canvas(canvas) }
        return .new
    }

    static func looksLikeLongText(_ text: String) -> Bool {
        guard text.count >= 200 else { return false }
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        guard lines.count >= 3 else { return false }
        return text.contains("# ") || text.contains("- ")
    }
}
