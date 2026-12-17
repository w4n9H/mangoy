import Foundation

/// 从输入条原文里抽出**本机已有文档路径**（只用于 `PathGate` 授权根）。
///
/// 不再判断输入"是什么类型"（网页 / 文档 / 长文 / 主题）：那由模型看原话自己决定；
/// 本地只做路径识别，因为读文件得先有授权根。
public enum InputParser {
    /// 纯函数、确定性。`fileExists` 注入用于测试（不碰真实磁盘）。
    public static func localRoots(in raw: String,
                                  fileExists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }) -> [URL] {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        // 整串就是一段长文：不做引用抽取 —— 把正文里的路径挖掉会把文章挖烂
        guard !looksLikeLongText(trimmed) else { return [] }

        let ns = trimmed as NSString
        let full = NSRange(location: 0, length: ns.length)
        let urlRanges = urlRegex.matches(in: trimmed, range: full).map(\.range)
        var roots: [URL] = []
        var seen = Set<String>()
        for match in pathRegex.matches(in: trimmed, range: full) {
            if urlRanges.contains(where: { NSIntersectionRange($0, match.range).length > 0 }) { continue }
            let raw = ns.substring(with: match.range)
            let expanded = (raw as NSString).expandingTildeInPath
            guard fileExists(expanded), seen.insert(expanded).inserted else { continue }
            roots.append(URL(fileURLWithPath: expanded))
        }
        return roots
    }

    // MARK: - 正则

    /// 只认 ASCII 的 URL 字符 —— 中文标点、汉字、中文括号自动在边界截断。
    private static let urlRegex = try! NSRegularExpression(
        pattern: #"https?://[A-Za-z0-9\-._~:/?#\[\]@!$&'()*+,;=%]+"#)

    /// 路径必须带 .md / .markdown / .txt 后缀；`~` 或 `/` 开头。
    private static let pathRegex = try! NSRegularExpression(
        pattern: #"(?:~|/)[^\s，。；、）】"'<>()（）]+\.(?:md|markdown|txt)"#,
        options: [.caseInsensitive])

    /// 粘进来的 Markdown：有 `# ` / `- ` 结构、≥ 3 行、≥ 200 字
    static func looksLikeLongText(_ text: String) -> Bool {
        guard text.count >= 200 else { return false }
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        guard lines.count >= 3 else { return false }
        return text.contains("# ") || text.contains("- ")
    }
}
