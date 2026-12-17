import Foundation

/// `create_canvas` / 成稿 JSON 的校验：**只管格式与下标**，不管内容配额。
///
/// 块数（1 块还是 20 块）、关系数（0 条也行）、每块长短都由模型按内容决定，
/// 这里不判"至少 4 块 / 至少 3 条边 / 每块 ≤200 字"——只把结构错误一次列全，让模型在同一条 loop 里改。
public enum DraftIssue: Hashable, Sendable {
    case unreadableJSON(String)
    case rootNotObject
    case missingKey(String)
    case wrongType(key: String, expected: String)
    case unknownValue(key: String, got: String, allowed: [String])
    case emptySections
    case relationOutOfRange(from: Int, to: Int, sectionCount: Int)
    case relationSelfLoop(Int)
    case relationDuplicate(from: Int, to: Int)

    /// 进工具反馈的原文：**指到键路径**，不写"格式不对"这种模型改不动的话。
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
        case .emptySections:
            return "`sections` 是空的：至少要有一块正文。"
        case .relationOutOfRange(let from, let to, let count):
            return "`relations` 里 from=\(from) / to=\(to) 越界：sections 只有 \(count) 个，下标是 0–\(count - 1)。"
        case .relationSelfLoop(let index):
            return "`relations` 里有一条 from == to == \(index)：关系两头不能是同一块。"
        case .relationDuplicate(let from, let to):
            return "`relations` 里 (from \(from) → to \(to)) 出现了不止一次，只留一条。"
        }
    }
}

public enum CanvasDraftValidator {

    public struct Check: Sendable {
        /// 能解出结构就有值（哪怕还有 issues）—— 标题/标签还能留着提示。
        public var draft: CanvasDraft?
        public var issues: [DraftIssue]

        public var isReady: Bool { draft != nil && issues.isEmpty }
    }

    public static func validate(_ json: String) -> Check {
        var issues: [DraftIssue] = []

        let cleaned = strippedFences(json)
        guard let data = cleaned.data(using: .utf8) else {
            return Check(draft: nil, issues: [.unreadableJSON("不是 UTF-8")])
        }
        let any: Any
        do {
            any = try JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
        } catch {
            return Check(draft: nil, issues: [.unreadableJSON(error.localizedDescription)])
        }
        guard let root = any as? [String: Any] else {
            return Check(draft: nil, issues: [.rootNotObject])
        }

        // ── title / tags（超了本地 clamp，不是错误）──────────────────
        var title = requiredString(root, "title", issues: &issues) ?? ""
        if title.count > CanvasDraft.maxTitleChars {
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

        if let rawSections = root["sections"] as? [Any], rawSections.isEmpty {
            issues.append(.emptySections)
        }
        guard !sections.isEmpty else {
            return Check(draft: nil, issues: issues)
        }

        // ── relations（下标必须落在 sections 里）────────────────────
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
                    guard let label = enumValue(object["label"], key: "\(path).label",
                                                as: RelationLabel.self, issues: &issues) else { continue }
                    guard let from = requiredInt(object, "from", path: path, issues: &issues),
                          let to = requiredInt(object, "to", path: path, issues: &issues) else { continue }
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

        let draft = CanvasDraft(title: title, tags: tags, sections: sections, relations: edges)
        return Check(draft: draft, issues: issues)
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
