import Foundation

/// 成稿 JSON 的校验与**一次修复**（P2 §4.2）。
///
/// 为什么不用 `Codable` 直接解：`DecodingError` 只报**第一个**错，而修复请求的正确形状是
/// "把整张错误清单一次带回去"；带着一条错重问，第二次还会撞在第三条上，等于把一次修复烧成三次。
public enum DraftIssue: Hashable, Sendable {
    case unreadableJSON(String)
    case rootNotObject
    case missingKey(String)
    case wrongType(key: String, expected: String)
    case unknownValue(key: String, got: String, allowed: [String])
    case tooFewSections(Int)
    case relationOutOfRange(from: Int, to: Int, sectionCount: Int)
    case relationSelfLoop(Int)
    case relationDuplicate(from: Int, to: Int)
    case relationsEmpty
    case relationsTooFew(Int)
    /// 单块写得比一块该有的多：这类**内容质量问题**模型能改，所以进修复清单，本地不截。
    case sectionTooLong(index: Int, chars: Int)
    /// 单块都不超、加起来啰嗦（9 块 × 110 字）：整张的总量预算。
    case bodyTooLong(chars: Int, blocks: Int)

    /// 能"修一次还这样也收下"的问题：长度、空关系。**它们不影响结构正确性**，
    /// 拿它们换一次降级（整张画布变素材原文）是亏的。
    public var isTolerable: Bool {
        switch self {
        case .relationsEmpty, .sectionTooLong, .bodyTooLong: return true
        default: return false
        }
    }

    /// 进修复提示的原文：**指到键路径**，不写"格式不对"这种模型改不动的话。
    public var message: String {
        switch self {
        case .unreadableJSON(let why):
            return "不是合法 JSON（\(why)）。只输出 JSON，不要解释、不要代码块围栏。"
        case .rootNotObject:
            return "顶层必须是对象 `{...}`，不是数组或别的。"
        case .missingKey(let key):
            return "缺键 `\(key)`。"
        case .wrongType(let key, let expected):
            return "`\(key)` 类型不对，要 \(expected)。"
        case .unknownValue(let key, let got, let allowed):
            return "`\(key)` 的取值 `\(got)` 不认识，只允许 \(allowed.joined(separator: " / "))。"
        case .tooFewSections(let count):
            return "`sections` 只有 \(count) 个，至少要 \(CanvasDraft.minSections) 个（每块讲一件事）。"
        case .relationOutOfRange(let from, let to, let count):
            return "`relations` 里 from=\(from) / to=\(to) 越界：sections 只有 \(count) 个，下标是 0–\(count - 1)。"
        case .relationSelfLoop(let index):
            return "`relations` 里有一条 from == to == \(index)：关系两头不能是同一块。"
        case .relationDuplicate(let from, let to):
            return "`relations` 里 (from \(from) → to \(to)) 出现了不止一次，只留一条。"
        case .relationsEmpty:
            return "`sections` 已经有 \(CanvasDraft.minSections) 块以上，但 `relations` 是空的：至少给 3 条（supports / cites / contrasts / extends）。"
        case .relationsTooFew(let count):
            return "`sections` 已经有 \(CanvasDraft.minSections) 块以上，`relations` 只有 \(count) 条：至少 3 条（supports / cites / contrasts / extends）。"
        case .sectionTooLong(let index, let chars):
            return "`sections[\(index)]` 正文 \(chars) 字，上限 \(CanvasDraft.maxSectionChars) 字。这块只该讲**一件事**：留一句结论（≤30 字）+ 至多两句支撑（各 ≤40 字），删掉背景铺垫、常识解释、过渡句。要说的多就拆成两块。"
        case .bodyTooLong(let chars, let blocks):
            return "全部 \(blocks) 块合计 \(chars) 字，超过总预算 \(CanvasDraft.maxBodyChars) 字。这张画布是**摘要**不是报告：每块删到能一眼看懂，只留读者不知道的那部分。"
        }
    }
}

/// 本地**已经**修掉的偏差（不重问模型，只是别让它悄悄发生）：截断、合并、丢关系。
public enum DraftNote: Hashable, Sendable {
    case mergedSections(Int)
    case titleTruncated(from: Int)
    case tagsTrimmed(dropped: Int)
    case textOverLimit(index: Int, chars: Int)
    case bodyOverLimit(chars: Int)
    case relationsDropped
    case repairFailed(String)
    case fallbackUsed(issueCount: Int)

    public var message: String {
        switch self {
        case .mergedSections(let count):
            return "多出 \(count) 段，已合并进最后一块（§4.2：上限 12 段）。"
        case .titleTruncated(let from):
            return "标题 \(from) 字，已截到 \(CanvasDraft.maxTitleChars) 字。"
        case .tagsTrimmed(let dropped):
            return "标签多出 \(dropped) 个，已丢掉（上限 \(CanvasDraft.maxTags) 个）。"
        case .textOverLimit(let index, let chars):
            return "第 \(index + 1) 块 \(chars) 字，超过 \(CanvasDraft.maxSectionChars) 字（没截，只是提示）。"
        case .bodyOverLimit(let chars):
            return "全部块合计 \(chars) 字，超过总预算 \(CanvasDraft.maxBodyChars) 字（没删，只是提示）。"
        case .relationsDropped:
            return "修复后关系仍是空的，按 §4.2 接受 0 条边（不造假边）。"
        case .repairFailed(let why):
            return "修复请求失败（\(why)），直接用原文降级落地。"
        case .fallbackUsed(let count):
            return "结构没成（\(count) 个问题），已按段落落地纯文本块。"
        }
    }
}

// MARK: - 校验

public enum CanvasDraftValidator {

    public struct Check: Sendable {
        /// 能解出结构就有值（哪怕还有 issues）—— 降级时拿它的标题/标签，别把模型唯一给对的东西丢了。
        public var draft: CanvasDraft?
        public var issues: [DraftIssue]
        public var notes: [DraftNote]

        public var isReady: Bool { draft != nil && issues.isEmpty }
    }

    public static func validate(_ json: String) -> Check {
        var issues: [DraftIssue] = []
        var notes: [DraftNote] = []

        let cleaned = strippedFences(json)
        guard let data = cleaned.data(using: .utf8) else {
            return Check(draft: nil, issues: [.unreadableJSON("不是 UTF-8")], notes: [])
        }
        let any: Any
        do {
            any = try JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
        } catch {
            return Check(draft: nil, issues: [.unreadableJSON(error.localizedDescription)], notes: [])
        }
        guard let root = any as? [String: Any] else {
            return Check(draft: nil, issues: [.rootNotObject], notes: [])
        }

        // ── title / tags ────────────────────────────────────────────
        var title = requiredString(root, "title", issues: &issues) ?? ""
        if title.count > CanvasDraft.maxTitleChars {
            notes.append(.titleTruncated(from: title.count))
            title = String(title.prefix(CanvasDraft.maxTitleChars))
        }

        var tags: [String] = []
        if let rawTags = root["tags"] {
            if let list = rawTags as? [Any] {
                for (i, item) in list.enumerated() {
                    guard let tag = item as? String else {
                        issues.append(.wrongType(key: "tags[\(i)]", expected: "字符串"))
                        continue
                    }
                    let trimmed = tag.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty { tags.append(trimmed) }
                }
            } else {
                issues.append(.wrongType(key: "tags", expected: "[字符串]"))
            }
        } else {
            issues.append(.missingKey("tags"))
        }
        if tags.count > CanvasDraft.maxTags {
            notes.append(.tagsTrimmed(dropped: tags.count - CanvasDraft.maxTags))
            tags = Array(tags.prefix(CanvasDraft.maxTags))
        }
        tags = tags.map { $0.count > CanvasDraft.maxTagChars ? String($0.prefix(CanvasDraft.maxTagChars)) : $0 }

        // ── sections ────────────────────────────────────────────────
        var sections: [CanvasDraft.Section] = []
        if let rawSections = root["sections"] {
            if let list = rawSections as? [Any] {
                for (i, element) in list.enumerated() {
                    guard let object = element as? [String: Any] else {
                        issues.append(.wrongType(key: "sections[\(i)]", expected: "对象"))
                        continue
                    }
                    let path = "sections[\(i)]"
                    guard let text = requiredString(object, "text", path: path, issues: &issues) else { continue }
                    let shape = enumValue(object["shape"], key: "\(path).shape", as: BlockShape.self, issues: &issues)
                    let tint = enumValue(object["tint"], key: "\(path).tint", as: BlockTint.self, issues: &issues)
                    let role = enumValue(object["role"], key: "\(path).role", as: DraftRole.self, issues: &issues)
                    sections.append(CanvasDraft.Section(text: text,
                                                        shape: shape ?? .card,
                                                        tint: tint ?? .plain,
                                                        role: role ?? .point))
                }
            } else {
                issues.append(.wrongType(key: "sections", expected: "[对象]"))
            }
        } else {
            issues.append(.missingKey("sections"))
        }

        guard !sections.isEmpty else {
            return Check(draft: nil, issues: issues, notes: notes)
        }
        if sections.count < CanvasDraft.minSections {
            issues.append(.tooFewSections(sections.count))
        }

        // ── relations（校验按**模型的原始下标**：合并前它看到的是 13 段）────
        var edges: [CanvasDraft.Edge] = []
        var seen = Set<[Int]>()
        if let rawRelations = root["relations"] {
            if let list = rawRelations as? [Any] {
                for (i, element) in list.enumerated() {
                    guard let object = element as? [String: Any] else {
                        issues.append(.wrongType(key: "relations[\(i)]", expected: "对象"))
                        continue
                    }
                    let path = "relations[\(i)]"
                    guard let from = requiredInt(object, "from", path: path, issues: &issues),
                          let to = requiredInt(object, "to", path: path, issues: &issues),
                          let label = enumValue(object["label"], key: "\(path).label",
                                                as: RelationLabel.self, issues: &issues) else { continue }
                    guard from >= 0, from < sections.count, to >= 0, to < sections.count else {
                        issues.append(.relationOutOfRange(from: from, to: to, sectionCount: sections.count))
                        continue
                    }
                    guard from != to else {
                        issues.append(.relationSelfLoop(from))
                        continue
                    }
                    guard seen.insert([from, to]).inserted else {
                        issues.append(.relationDuplicate(from: from, to: to))
                        continue
                    }
                    edges.append(CanvasDraft.Edge(from: from, to: to, label: label))
                }
            } else {
                issues.append(.wrongType(key: "relations", expected: "[对象]"))
            }
        } else {
            issues.append(.missingKey("relations"))
        }
        // §4.2：sections ≥ 4 时 relations ≥ 3（schema 里写死的）；空是它的特例，单独一档
        if let list = root["relations"] as? [Any], sections.count >= CanvasDraft.minSections {
            if list.isEmpty {
                issues.append(.relationsEmpty)
            } else if edges.count < 3 {
                issues.append(.relationsTooFew(edges.count))
            }
        }

        // ── 超过 12 段：截到 12、多出的合并进最后一块（§4.2，本地可修，不重问）──
        if sections.count > CanvasDraft.maxSections {
            let extras = sections.dropFirst(CanvasDraft.maxSections)
            let last = CanvasDraft.maxSections - 1
            let merged = extras.map(\.text).joined(separator: "\n\n")
            sections[last].text += "\n\n" + merged + "\n\n（已合并 \(extras.count) 段）"
            sections = Array(sections.prefix(CanvasDraft.maxSections))
            notes.append(.mergedSections(extras.count))
            // 指向被合并段的关系改指最后一块，别把真实关系丢掉
            var remapped = Set<[Int]>()
            edges = edges.compactMap { edge in
                var edge = edge
                edge.from = min(edge.from, last)
                edge.to = min(edge.to, last)
                guard edge.from != edge.to, remapped.insert([edge.from, edge.to]).inserted else { return nil }
                return edge
            }
        }

        // 一块该有的量是"一个论断"（200 字）；整张该有的量是"一张摘要"（2000 字）。
        // 两条都进修复清单 —— 模型删得动，本地截不了（截就是悄悄丢正文）。
        for (i, section) in sections.enumerated() where section.text.count > CanvasDraft.maxSectionChars {
            issues.append(.sectionTooLong(index: i, chars: section.text.count))
        }
        let bodyChars = sections.reduce(0) { $0 + $1.text.count }
        if bodyChars > CanvasDraft.maxBodyChars {
            issues.append(.bodyTooLong(chars: bodyChars, blocks: sections.count))
        }

        let draft = CanvasDraft(title: title, tags: tags, sections: sections, relations: edges)
        return Check(draft: draft, issues: issues, notes: notes)
    }

    // MARK: 取值

    private static func strippedFences(_ json: String) -> String {
        var text = json.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.hasPrefix("```") else { return text }
        if let firstBreak = text.firstIndex(of: "\n") {
            text = String(text[text.index(after: firstBreak)...])
        }
        if text.hasSuffix("```") { text = String(text.dropLast(3)) }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func requiredString(_ object: [String: Any], _ key: String,
                                       path: String? = nil, issues: inout [DraftIssue]) -> String? {
        let full = path.map { "\($0).\(key)" } ?? key
        guard let any = object[key] else {
            issues.append(.missingKey(full))
            return nil
        }
        guard let text = any as? String else {
            issues.append(.wrongType(key: full, expected: "字符串"))
            return nil
        }
        return text
    }

    private static func requiredInt(_ object: [String: Any], _ key: String,
                                    path: String, issues: inout [DraftIssue]) -> Int? {
        let full = "\(path).\(key)"
        guard let any = object[key] else {
            issues.append(.missingKey(full))
            return nil
        }
        // ⚠️ 不能用 `any is Bool` 判布尔：NSNumber 到 Bool 的桥接会把 **0 和 1 认成 Bool**
        // （实测：关系 from=0 / to=1 全被当布尔丢掉，只剩 from=2→3 那一条活着）。只能比 CFTypeID。
        guard let number = any as? NSNumber else {
            issues.append(.wrongType(key: full, expected: "整数"))
            return nil
        }
        guard CFGetTypeID(number) != CFBooleanGetTypeID() else {
            issues.append(.wrongType(key: full, expected: "整数"))
            return nil
        }
        let value = number.doubleValue
        guard value.rounded() == value, abs(value) < 1e9 else {
            issues.append(.wrongType(key: full, expected: "整数"))
            return nil
        }
        return Int(value)
    }

    private static func enumValue<T: RawRepresentable & CaseIterable>(
        _ any: Any?, key: String, as type: T.Type, issues: inout [DraftIssue]
    ) -> T? where T.RawValue == String {
        let allowed = T.allCases.map(\.rawValue)
        guard let any else {
            issues.append(.missingKey(key))
            return nil
        }
        guard let raw = any as? String else {
            issues.append(.wrongType(key: key, expected: "字符串（\(allowed.joined(separator: " / "))）"))
            return nil
        }
        guard let value = T(rawValue: raw) else {
            issues.append(.unknownValue(key: key, got: raw, allowed: allowed))
            return nil
        }
        return value
    }
}

// MARK: - 一次修复

public enum DraftOutcome: Sendable {
    case ready(CanvasDraft, notes: [DraftNote])
    case fallback(CanvasDraft, notes: [DraftNote])

    public var draft: CanvasDraft {
        switch self {
        case .ready(let draft, _): return draft
        case .fallback(let draft, _): return draft
        }
    }

    public var notes: [DraftNote] {
        switch self {
        case .ready(_, let notes), .fallback(_, let notes): return notes
        }
    }

    public var isFallback: Bool {
        if case .fallback = self { return true }
        return false
    }
}

/// "校验 → 修一次 → 再校验 → 降级"这条链（§4.2）。**只有一次修复**，不存在重试整条流水线。
public struct DraftAssembler: Sendable {
    /// 真正发请求的那一步由调用方注入（P2.5 用 `ChatClient` 发一条 user 消息）。
    public typealias Repair = @Sendable (_ previousJSON: String, _ issues: [DraftIssue]) async throws -> String

    private let repair: Repair

    public init(repair: @escaping Repair) {
        self.repair = repair
    }

    public func assemble(json raw: String, materials: [String]) async -> DraftOutcome {
        let first = CanvasDraftValidator.validate(raw)
        var notes = first.notes
        if first.isReady, let draft = first.draft {
            return .ready(draft, notes: notes)
        }

        var last = first
        do {
            let repaired = try await repair(raw, first.issues)
            last = CanvasDraftValidator.validate(repaired)
            notes += last.notes
            if last.isReady, let draft = last.draft {
                return .ready(draft, notes: notes)
            }
            // 结构对了、只剩"内容层面"的问题（偏长 / 关系空）就收下：为它们换一次降级是亏的
            // —— 降级等于把整张画布换成素材原文，比"偏长"糟得多（§4.2）。
            if let draft = last.draft, last.issues.allSatisfy(\.isTolerable) {
                if last.issues.contains(.relationsEmpty) { notes.append(.relationsDropped) }
                notes += last.issues.compactMap(Self.note(for:))
                return .ready(draft, notes: notes)
            }
        } catch {
            notes.append(.repairFailed(error.localizedDescription))
        }

        notes.append(.fallbackUsed(issueCount: max(last.issues.count, 1)))
        let draft = CanvasDraft.fallback(materials: materials,
                                         title: last.draft?.title,
                                         tags: last.draft?.tags ?? [])
        return .fallback(draft, notes: notes)
    }

    /// 收下时不静默：长度问题转成界面上的灰字提示（§6.1）。
    private static func note(for issue: DraftIssue) -> DraftNote? {
        switch issue {
        case .sectionTooLong(let index, let chars): return .textOverLimit(index: index, chars: chars)
        case .bodyTooLong(let chars, _): return .bodyOverLimit(chars: chars)
        default: return nil
        }
    }
}

/// 把错误清单拼成**一条** user 消息（§4.2）。别拆成多轮：多一轮就是多一次付费调用。
public enum DraftRepairPrompt {
    public static func userMessage(issues: [DraftIssue]) -> String {
        let list = issues.map { "· " + $0.message }.joined(separator: "\n")
        return """
        上一版 JSON 没通过校验，问题如下：
        \(list)

        只重发完整的 JSON（顶层一个对象），不改别的：不要解释、不要 Markdown 代码块围栏。
        """
    }
}
