import Foundation

/// 一条输入条喂进来的东西（§6.1 的四分支）。**识别在本地做、零 token**，
/// 且结果要立刻显示成标签 —— 识别错时用户能看懂"为什么走错路"。
public enum AgentInput: Hashable, Sendable {
    case url(String)
    case file(URL)
    case longText(String)
    case topic(String)

    public var label: String {
        switch self {
        case .url: return "网页"
        case .file: return "文档"
        case .longText: return "长文"
        case .topic: return "主题"
        }
    }
}

public enum InputClassifier {
    /// 判据顺序就是文档顺序：URL → 文件 → 长文 → 主题。
    /// - Parameter fileExists: 注入用（测试不碰真实磁盘）
    public static func classify(_ raw: String,
                                fileExists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }) -> AgentInput {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)

        if isSingleURL(trimmed) { return .url(trimmed) }

        let expanded = (trimmed as NSString).expandingTildeInPath
        if trimmed.hasPrefix("/") || trimmed.hasPrefix("~"), !trimmed.contains("\n"),
           isDocumentExtension(expanded), fileExists(expanded) {
            return .file(URL(fileURLWithPath: expanded))
        }

        if looksLikeLongText(trimmed) { return .longText(trimmed) }
        return .topic(trimmed)
    }

    /// 单个 http(s) 地址（允许尾随标点被用户连带粘进来）
    static func isSingleURL(_ text: String) -> Bool {
        guard text.count <= UrlGuard.maxURLChars, !text.contains(" "), !text.contains("\n") else { return false }
        let lower = text.lowercased()
        guard lower.hasPrefix("http://") || lower.hasPrefix("https://") else { return false }
        return URL(string: text) != nil
    }

    static func isDocumentExtension(_ path: String) -> Bool {
        ["md", "markdown", "txt"].contains(URL(fileURLWithPath: path).pathExtension.lowercased())
    }

    /// 粘进来的 Markdown：有 `# ` / `- ` 结构、≥ 3 行、≥ 200 字
    static func looksLikeLongText(_ text: String) -> Bool {
        guard text.count >= 200 else { return false }
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        guard lines.count >= 3 else { return false }
        return text.contains("# ") || text.contains("- ")
    }
}
