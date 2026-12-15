import Foundation

/// 画布摘要（P2a §5）：**只给内容，不给坐标**。
///
/// 坐标一律不进摘要 —— 模型看到坐标就会自己算位置、提 `frame`，而排版是本地的事。
/// 真正需要位置时，由本地在回喂里说（"b3 现在高 218，下方 b6 会被推下 40"）。
public enum CanvasSummary {
    /// 每块正文预览的字数：常规 60，块数超过 15 时压到 18（§10 摘要超预算）
    public static let previewChars = 60
    public static let compactPreviewChars = 18
    public static let compactThreshold = 15

    public static func render(_ snapshot: CanvasSnapshot, aliases: CanvasAliasTable) -> String {
        let compact = snapshot.items.count > compactThreshold
        let limit = compact ? compactPreviewChars : previewChars

        var lines: [String] = []
        lines.append("画布「\(oneLine(snapshot.title, limit: 40))」"
                     + "\(Int(snapshot.size.width))×\(Int(snapshot.size.height))，"
                     + "\(snapshot.items.count) 块，\(snapshot.relations.count) 关系")

        for item in snapshot.items {
            let alias = aliases.alias(for: item.id) ?? "?"
            var parts = ["\(alias) [\(item.kind.rawValue)]"]
            if let title = item.title?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty {
                parts.append("「\(oneLine(title, limit: 30))」")
            }
            let body = oneLine(item.text, limit: limit)
            if !body.isEmpty { parts.append(body) }
            lines.append(parts.joined(separator: " "))
        }

        if !snapshot.relations.isEmpty {
            let list = snapshot.relations.map { relation in
                "\(aliases.alias(for: relation.from) ?? "?")→\(aliases.alias(for: relation.to) ?? "?") \(relation.label.chineseName)"
            }
            lines.append("关系：" + list.joined(separator: "；"))
        }
        return lines.joined(separator: "\n")
    }

    /// 单行化 + 截断：正文里的换行不能让摘要变成 9 行一块。
    static func oneLine(_ text: String, limit: Int) -> String {
        let collapsed = text.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        guard collapsed.count > limit else { return collapsed }
        return String(collapsed.prefix(limit)) + "…"
    }
}
