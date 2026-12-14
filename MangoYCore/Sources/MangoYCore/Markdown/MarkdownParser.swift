import Foundation

/// 手写的 Markdown 子集解析（P1 §7.8 第 3 条）。
///
/// 三条立场：
/// 1. **永不抛错**：认不出的语法按字面文本走，块永远显示得出来；
/// 2. **不做嵌套列表模型**：只记每项的缩进深度（0…3），渲染按深度缩进——真嵌套是 P2 的事；
/// 3. **段落内换行保留**（`.softBreak`），不按 CommonMark 折成空格：块内的换行是手写意图。
public enum MarkdownParser {

    // MARK: - 块级

    public static func parse(_ source: String) -> [MarkdownBlock] {
        let lines = source
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map(String.init)

        var blocks: [MarkdownBlock] = []
        var index = 0

        while index < lines.count {
            let body = split(lines[index]).body
            if body.isEmpty {
                index += 1
                continue
            }

            // 围栏代码块：内容原样保留（这是唯一不解析的一段）
            if let language = fenceLanguage(body) {
                var collected: [String] = []
                index += 1
                while index < lines.count {
                    if fenceLanguage(split(lines[index]).body) != nil {
                        index += 1
                        break
                    }
                    collected.append(lines[index])
                    index += 1
                }
                blocks.append(.codeBlock(language: language, code: collected.joined(separator: "\n")))
                continue
            }

            if let heading = heading(body) {
                blocks.append(.heading(level: heading.level, inline: parseInline(heading.text)))
                index += 1
                continue
            }

            if isRule(body) {
                blocks.append(.rule)
                index += 1
                continue
            }

            if let formula = formulaBlock(body) {
                if let single = formula {
                    blocks.append(.formula(single))
                    index += 1
                    continue
                }
                // 独占一行的 `$$`：收到底，直到下一个 `$$`
                var collected: [String] = []
                index += 1
                while index < lines.count {
                    if split(lines[index]).body == "$$" {
                        index += 1
                        break
                    }
                    collected.append(lines[index])
                    index += 1
                }
                blocks.append(.formula(collected.joined(separator: "\n")))
                continue
            }

            if body.hasPrefix(">") {
                var paragraphs: [[MarkdownInline]] = []
                var current: [MarkdownInline] = []
                while index < lines.count {
                    let (_, quoted) = split(lines[index])
                    guard quoted.hasPrefix(">") else { break }
                    let inner = String(quoted.dropFirst()).trimmingCharacters(in: .whitespaces)
                    if inner.isEmpty {
                        if !current.isEmpty { paragraphs.append(current); current = [] }
                    } else {
                        if !current.isEmpty { current.append(.softBreak) }
                        current.append(contentsOf: parseInline(inner))
                    }
                    index += 1
                }
                if !current.isEmpty { paragraphs.append(current) }
                if !paragraphs.isEmpty { blocks.append(.quote(paragraphs)) }
                continue
            }

            if let marker = listMarker(body) {
                let parsed = parseList(lines: lines, start: index, first: marker)
                blocks.append(parsed.block)
                index = parsed.next
                continue
            }

            // 段落：吃到空行或下一个块的开头
            var inline: [MarkdownInline] = []
            while index < lines.count {
                let (_, line) = split(lines[index])
                if startsBlock(line) { break }
                if !inline.isEmpty { inline.append(.softBreak) }
                inline.append(contentsOf: parseInline(line))
                index += 1
            }
            if inline.isEmpty {
                // 理论上到不了；真到了也必须前进，否则死循环
                index += 1
            } else {
                blocks.append(.paragraph(inline))
            }
        }

        return blocks
    }

    // MARK: - 列表

    private enum ListMarker: Equatable {
        case bullet(checked: Bool?)
        case ordered(number: Int)

        var isBullet: Bool { if case .bullet = self { return true }; return false }
    }

    private static func parseList(
        lines: [String],
        start: Int,
        first: ListMarker
    ) -> (block: MarkdownBlock, next: Int) {
        var items: [MarkdownListItem] = []
        var index = start
        let orderedStart: Int
        if case .ordered(let number) = first { orderedStart = number } else { orderedStart = 1 }

        while index < lines.count {
            let (indent, body) = split(lines[index])
            if body.isEmpty {
                // 空行之后还是同类列表项就继续，否则列表结束
                var probe = index + 1
                while probe < lines.count, split(lines[probe]).body.isEmpty { probe += 1 }
                guard probe < lines.count, let next = listMarker(split(lines[probe]).body),
                      next.isBullet == first.isBullet else { break }
                index = probe
                continue
            }

            if let marker = listMarker(body) {
                guard marker.isBullet == first.isBullet else { break }
                let depth = min(indent / 2, 3)
                switch marker {
                case .bullet(let checked):
                    items.append(MarkdownListItem(depth: depth, inline: parseInline(itemText(body)), checked: checked))
                case .ordered:
                    items.append(MarkdownListItem(depth: depth, inline: parseInline(itemText(body)), checked: nil))
                }
                index += 1
                continue
            }

            // 缩进的续行并进上一条（手写时换行续写很常见）
            if !items.isEmpty, indent > 0 {
                items[items.count - 1].inline.append(.softBreak)
                items[items.count - 1].inline.append(contentsOf: parseInline(body))
                index += 1
                continue
            }

            break
        }

        let block: MarkdownBlock = first.isBullet
            ? .bulletList(items)
            : .orderedList(start: orderedStart, items: items)
        return (block, index)
    }

    // MARK: - 行级识别

    private static func split(_ line: String) -> (indent: Int, body: String) {
        var indent = 0
        var rest = Substring(line)
        while let first = rest.first, first == " " || first == "\t" {
            indent += first == "\t" ? 2 : 1
            rest = rest.dropFirst()
        }
        return (indent, String(rest).trimmingCharacters(in: .whitespaces))
    }

    private static func fenceLanguage(_ body: String) -> String? {
        guard body.hasPrefix("```") else { return nil }
        let info = body.dropFirst(3).trimmingCharacters(in: .whitespaces)
        return info.isEmpty ? "" : info
    }

    private static func heading(_ body: String) -> (level: Int, text: String)? {
        var level = 0
        var rest = Substring(body)
        while let first = rest.first, first == "#", level < 6 {
            level += 1
            rest = rest.dropFirst()
        }
        guard level > 0 else { return nil }
        if let first = rest.first, first != " " { return nil }
        return (level, String(rest).trimmingCharacters(in: .whitespaces))
    }

    private static func isRule(_ body: String) -> Bool {
        let compact = body.filter { !$0.isWhitespace }
        guard compact.count >= 3, let first = compact.first, "-*_".contains(first) else { return false }
        return compact.allSatisfy { $0 == first }
    }

    /// `nil` = 不是公式块；`.some(nil)` = 独占一行的 `$$`；
    /// `.some(.some(x))` = 单行 `$$x$$`。
    private static func formulaBlock(_ body: String) -> String?? {
        if body == "$$" { return .some(nil) }
        guard body.hasPrefix("$$"), body.hasSuffix("$$"), body.count > 4 else { return nil }
        let inner = body.dropFirst(2).dropLast(2).trimmingCharacters(in: .whitespaces)
        return inner.isEmpty ? .some(nil) : .some(.some(inner))
    }

    private static func listMarker(_ body: String) -> ListMarker? {
        if let first = body.first, "-*+".contains(first), body.count > 1 {
            let afterMarker = body.index(after: body.startIndex)
            guard body[afterMarker] == " " else { return nil }
            let rest = body[body.index(after: afterMarker)...].trimmingCharacters(in: .whitespaces)
            if rest == "[ ]" { return .bullet(checked: false) }
            if rest == "[x]" || rest == "[X]" { return .bullet(checked: true) }
            for prefix in ["[ ] ", "[x] ", "[X] "] where rest.hasPrefix(prefix) {
                return .bullet(checked: prefix != "[ ] ")
            }
            return .bullet(checked: nil)
        }

        var digits = ""
        var rest = Substring(body)
        while let first = rest.first, first.isNumber, digits.count < 4 {
            digits.append(first)
            rest = rest.dropFirst()
        }
        guard !digits.isEmpty, let number = Int(digits), rest.hasPrefix(". ") else { return nil }
        return .ordered(number: number)
    }

    private static func itemText(_ body: String) -> String {
        // 去掉标记（`- ` / `1. `）与任务框
        var text: String
        if let first = body.first, "-*+".contains(first) {
            text = String(body.dropFirst(2))
        } else if let dot = body.firstIndex(of: ".") {
            text = String(body[body.index(after: dot)...])
        } else {
            text = body
        }
        text = text.trimmingCharacters(in: .whitespaces)
        for prefix in ["[ ] ", "[x] ", "[X] "] where text.hasPrefix(prefix) {
            text = String(text.dropFirst(prefix.count))
        }
        return text.trimmingCharacters(in: .whitespaces)
    }

    private static func startsBlock(_ body: String) -> Bool {
        if body.isEmpty { return true }
        if body.hasPrefix("```") { return true }
        if heading(body) != nil { return true }
        if isRule(body) { return true }
        if body.hasPrefix("$$") { return true }
        if body.hasPrefix(">") { return true }
        if listMarker(body) != nil { return true }
        return false
    }

    // MARK: - 行内

    public static func parseInline(_ source: String) -> [MarkdownInline] {
        parseInline(source, depth: 0)
    }

    private static func parseInline(_ source: String, depth: Int) -> [MarkdownInline] {
        guard depth < 8 else { return [.text(source)] }
        let chars = Array(source)
        var out: [MarkdownInline] = []
        var buffer = ""
        var index = 0

        func flush() {
            if !buffer.isEmpty {
                out.append(.text(buffer))
                buffer = ""
            }
        }

        while index < chars.count {
            let char = chars[index]

            if char == "\\", index + 1 < chars.count {
                buffer.append(chars[index + 1])
                index += 2
                continue
            }

            if char == "`" {
                let run = runLength(chars, from: index, char: "`")
                if let close = closingRun(chars, marker: "`", size: run, from: index + run) {
                    flush()
                    out.append(.code(String(chars[(index + run)..<close])))
                    index = close + run
                    continue
                }
                buffer.append(String(repeating: "`", count: run))
                index += run
                continue
            }

            if char == "*" || char == "_" {
                let maxRun = min(runLength(chars, from: index, char: char), 2)
                var matched = false
                if maxRun >= 2, let (inner, next) = delimited(chars, marker: String(repeating: char, count: 2), from: index, depth: depth) {
                    flush()
                    out.append(.strong(inner))
                    index = next
                    matched = true
                } else if let (inner, next) = delimited(chars, marker: String(char), from: index, depth: depth) {
                    flush()
                    out.append(.emphasis(inner))
                    index = next
                    matched = true
                }
                if matched { continue }
                buffer.append(char)
                index += 1
                continue
            }

            if char == "~", index + 1 < chars.count, chars[index + 1] == "~" {
                if let (inner, next) = delimited(chars, marker: "~~", from: index, depth: depth) {
                    flush()
                    out.append(.strikethrough(inner))
                    index = next
                    continue
                }
            }

            if char == "[" {
                if let link = parseLink(chars, from: index, depth: depth) {
                    flush()
                    out.append(link.inline)
                    index = link.next
                    continue
                }
            }

            if char == "$" {
                if let formula = parseFormula(chars, from: index) {
                    flush()
                    out.append(.formula(formula.text))
                    index = formula.next
                    continue
                }
            }

            buffer.append(char)
            index += 1
        }

        flush()
        return out
    }

    private static func parseLink(_ chars: [Character], from index: Int, depth: Int) -> (inline: MarkdownInline, next: Int)? {
        guard let closeBracket = firstIndex(chars, of: "]", from: index + 1) else { return nil }
        guard closeBracket + 1 < chars.count, chars[closeBracket + 1] == "(" else { return nil }
        guard let closeParen = firstIndex(chars, of: ")", from: closeBracket + 2) else { return nil }
        let text = String(chars[(index + 1)..<closeBracket])
        let url = String(chars[(closeBracket + 2)..<closeParen]).trimmingCharacters(in: .whitespaces)
        guard !url.isEmpty else { return nil }
        return (.link(text: parseInline(text, depth: depth + 1), url: url), closeParen + 1)
    }

    private static func parseFormula(_ chars: [Character], from index: Int) -> (text: String, next: Int)? {
        // `$…$`：闭合的 `$` 必须在同一行内，且内容非空
        var probe = index + 1
        while probe < chars.count, chars[probe] != "\n" {
            if chars[probe] == "$" {
                let inner = String(chars[(index + 1)..<probe]).trimmingCharacters(in: .whitespaces)
                guard !inner.isEmpty else { return nil }
                return (inner, probe + 1)
            }
            probe += 1
        }
        return nil
    }

    /// 成对定界符：opener 后面不能是空格，closer 前面不能是空格（否则 `* 强调 *` 会被误认）。
    private static func delimited(
        _ chars: [Character],
        marker: String,
        from index: Int,
        depth: Int
    ) -> ([MarkdownInline], Int)? {
        let markerChars = Array(marker)
        let contentStart = index + markerChars.count
        guard contentStart < chars.count, chars[contentStart] != " ", chars[contentStart] != "\n" else { return nil }

        var probe = contentStart + 1
        while probe + markerChars.count <= chars.count {
            if chars[probe] == markerChars[0], matches(chars, at: probe, marker: markerChars),
               chars[probe - 1] != " ", chars[probe - 1] != "\n" {
                let inner = String(chars[contentStart..<probe])
                return (parseInline(inner, depth: depth + 1), probe + markerChars.count)
            }
            probe += 1
        }
        return nil
    }

    private static func matches(_ chars: [Character], at index: Int, marker: [Character]) -> Bool {
        guard index + marker.count <= chars.count else { return false }
        for offset in 0..<marker.count where chars[index + offset] != marker[offset] { return false }
        return true
    }

    private static func runLength(_ chars: [Character], from index: Int, char: Character) -> Int {
        var length = 0
        while index + length < chars.count, chars[index + length] == char { length += 1 }
        return length
    }

    private static func closingRun(_ chars: [Character], marker: Character, size: Int, from index: Int) -> Int? {
        var probe = index
        while probe + size <= chars.count {
            if chars[probe] == marker {
                let run = runLength(chars, from: probe, char: marker)
                if run >= size { return probe }
                probe += run
                continue
            }
            probe += 1
        }
        return nil
    }

    private static func firstIndex(_ chars: [Character], of target: Character, from index: Int) -> Int? {
        var probe = index
        while probe < chars.count {
            if chars[probe] == target { return probe }
            probe += 1
        }
        return nil
    }
}
