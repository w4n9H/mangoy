import Foundation

/// 别名表（P2a §4）：摘要里给模型看的是 `b1…b9`，执行前查回真 `BlockID`。
///
/// **整轮固定**：一旦分配就不改不重排 —— 删掉 b2 之后 b3 还是 b3，
/// 否则模型手里的旧编号全失效，它会拿错块改（比"编号有洞"糟得多）。
public final class CanvasAliasTable: @unchecked Sendable {
    private var aliasByID: [BlockID: String] = [:]
    private var idByAlias: [String: BlockID] = [:]
    private var nextIndex = 1

    public init() {}

    /// loop 开始时按画布顺序填表（旧语义；P3 起 loop 走 `sync(from:present:)` 用画布级稳定号）
    public func seed(_ ids: [BlockID]) {
        for id in ids where aliasByID[id] == nil { register(id) }
    }

    /// 与画布级 `CanvasAliasBook` 对齐（P3 §4.2）：只保留**当前还在画布上**的块，
    /// 删掉的块在表里消失（模型再引用它就是 unknown_block），但号不回收（`nextIndex` 跟着画布走）。
    public func sync(from book: CanvasAliasBook, present: Set<BlockID>) {
        let kept = book.mapping.filter { present.contains($0.value) }
        idByAlias = kept
        aliasByID = Dictionary(uniqueKeysWithValues: kept.map { ($0.value, $0.key) })
        nextIndex = book.nextAliasNumber
    }

    @discardableResult
    public func register(_ id: BlockID) -> String {
        if let existing = aliasByID[id] { return existing }
        let alias = "b\(nextIndex)"
        nextIndex += 1
        aliasByID[id] = alias
        idByAlias[alias] = id
        return alias
    }

    public func remove(_ id: BlockID) {
        guard let alias = aliasByID.removeValue(forKey: id) else { return }
        idByAlias.removeValue(forKey: alias)
    }

    public func alias(for id: BlockID) -> String? { aliasByID[id] }
    public func id(for alias: String) -> BlockID? { idByAlias[alias] }
    public var isErased: Bool { idByAlias.isEmpty }
}

/// 校验时需要的画布快照（纯数据，不依赖 store）。
public struct CanvasSnapshot: Hashable, Sendable {
    public struct Item: Hashable, Sendable {
        public var id: BlockID
        public var kind: BlockKind
        public var title: String?
        public var text: String
        public var frame: Frame
        public var style: BlockStyle

        public init(id: BlockID, kind: BlockKind = .text, title: String? = nil,
                    text: String, frame: Frame = Frame(x: 0, y: 0, width: 360, height: 120),
                    style: BlockStyle = .default) {
            self.id = id
            self.kind = kind
            self.title = title
            self.text = text
            self.frame = frame
            self.style = style
        }
    }

    public var canvasID: CanvasID
    public var title: String
    public var size: Size
    /// 展示顺序：先 y 再 x（跟画布上看起来的顺序一致）
    public var items: [Item]
    public var relations: [Relation]

    public init(canvasID: CanvasID, title: String, size: Size, items: [Item], relations: [Relation]) {
        self.canvasID = canvasID
        self.title = title
        self.size = size
        self.items = items
        self.relations = relations
    }

    public var totalChars: Int { items.reduce(0) { $0 + $1.text.count } }
    public func item(_ id: BlockID) -> Item? { items.first { $0.id == id } }
    public func hasRelation(from: BlockID, to: BlockID, label: RelationLabel) -> Bool {
        relations.contains { $0.from == from && $0.to == to && $0.label == label }
    }
}

/// `set_style` 的补丁：只改给出的那几项（不是整体覆盖 —— 模型不知道当前全貌时整体覆盖会丢东西）。
public struct BlockStylePatch: Hashable, Sendable {
    public var shape: BlockShape?
    public var tint: BlockTint?
    public var fontScale: FontScale?
    public var align: BlockAlign?

    public init(shape: BlockShape? = nil, tint: BlockTint? = nil,
                fontScale: FontScale? = nil, align: BlockAlign? = nil) {
        self.shape = shape
        self.tint = tint
        self.fontScale = fontScale
        self.align = align
    }

    public func applied(to style: BlockStyle) -> BlockStyle {
        BlockStyle(shape: shape ?? style.shape,
                   tint: tint ?? style.tint,
                   fontScale: fontScale ?? style.fontScale,
                   align: align ?? style.align)
    }
}

/// `add_block` 的来源：网页或本地文件。**必须写明是哪一种或显式 null**（§4）。
public enum SourceSpec: Hashable, Sendable {
    case url(String)
    case path(String)
}

/// 一个校验通过的画布动作（已经换成了真 `BlockID`）。
public enum CanvasOp: Hashable, Sendable {
    case get(block: BlockID)
    case updateText(block: BlockID, text: String)
    case renameBlock(block: BlockID, title: String?)
    case setStyle(block: BlockID, patch: BlockStylePatch)
    case addBlock(after: BlockID?, kind: BlockKind, title: String?, text: String, source: SourceSpec?)
    case deleteBlock(block: BlockID)
    case addRelation(from: BlockID, to: BlockID, label: RelationLabel)
    case removeRelation(from: BlockID, to: BlockID, label: RelationLabel)
    case done(summary: String)
}

// MARK: - 校验

public enum CanvasOpValidator {

    public static let maxTitleChars = 60
    public static let maxSummaryChars = 80
    public static let maxDeletePerTurn = 2

    /// 只接受可写 layout 的 kind；`group` 不给模型建（它会建出套娃分组）。
    private static let addableKinds: [BlockKind] = [.text, .webSummary, .docSummary]

    private static let allowedFields: [String: Set<String>] = [
        "get": ["block"],
        "update_text": ["block", "text"],
        "rename_block": ["block", "title"],
        "set_style": ["block", "shape", "tint", "font_scale", "align"],
        "add_block": ["after", "kind", "title", "text", "source"],
        "delete_block": ["block"],
        "add_relation": ["from", "to", "label"],
        "remove_relation": ["from", "to", "label"],
        "done": ["summary"],
    ]

    /// 把 `{"tool":"canvas",...}` 或 `{"tool":"done",...}` 校验成一个 `CanvasOp`。
    public static func validate(_ call: ToolCall,
                                snapshot: CanvasSnapshot,
                                aliases: CanvasAliasTable,
                                deletedSoFar: Int = 0,
                                sourceGate: PathGate? = nil) throws -> CanvasOp {
        if call.tool == .done {
            let summary = try string(call["summary"], key: "summary", required: true) ?? ""
            guard summary.count <= maxSummaryChars else {
                throw ToolFailure(code: .textTooLong, message: "summary \(summary.count) 字，上限 \(maxSummaryChars)",
                                  hint: "一句话说清改了什么")
            }
            return .done(summary: summary)
        }
        guard call.tool == .canvas else {
            throw ToolFailure(code: .unknownTool, message: "\(call.tool.rawValue) 不是画布工具", hint: nil)
        }
        guard let rawType = call["type"] else {
            throw ToolFailure(code: .missingField, message: "缺 `type`",
                              hint: "写 type：\(allowedFields.keys.sorted().joined(separator: " / "))")
        }
        guard let type = rawType.stringValue else {
            throw ToolFailure(code: .wrongType, message: "`type` 要是字符串", hint: nil)
        }
        guard let allowed = allowedFields[type] else {
            throw ToolFailure(code: .unknownType, message: "不认识的 type `\(type)`",
                              hint: "只能是：\(allowedFields.keys.sorted().joined(separator: " / "))")
        }
        var fields = call.fields
        fields.removeValue(forKey: "type")
        try checkFields(fields, allowed: allowed, type: type)

        switch type {
        case "done":
            let summary = try string(fields["summary"], key: "summary", required: false) ?? ""
            guard summary.count <= maxSummaryChars else {
                throw ToolFailure(code: .textTooLong, message: "summary \(summary.count) 字，上限 \(maxSummaryChars)",
                                  hint: "一句话说清改了什么")
            }
            return .done(summary: summary)

        case "get":
            return .get(block: try block(fields["block"], key: "block", aliases: aliases))

        case "update_text":
            let id = try block(fields["block"], key: "block", aliases: aliases)
            let text = try string(fields["text"], key: "text", required: true) ?? ""
            try checkTextBudget(text, replacing: snapshot.item(id)?.text.count ?? 0, in: snapshot)
            return .updateText(block: id, text: text)

        case "rename_block":
            let id = try block(fields["block"], key: "block", aliases: aliases)
            guard let value = fields["title"] else {
                throw ToolFailure(code: .missingField, message: "缺 `title`（要清空就写 null）", hint: nil)
            }
            let title: String?
            if value.isNull {
                title = nil
            } else if let text = value.stringValue {
                guard text.count <= maxTitleChars else {
                    throw ToolFailure(code: .textTooLong, message: "title \(text.count) 字，上限 \(maxTitleChars)", hint: nil)
                }
                title = text
            } else {
                throw ToolFailure(code: .wrongType, message: "`title` 要是字符串或 null", hint: nil)
            }
            return .renameBlock(block: id, title: title)

        case "set_style":
            let id = try block(fields["block"], key: "block", aliases: aliases)
            let patch = BlockStylePatch(
                shape: try enumValue(fields["shape"], key: "shape", as: BlockShape.self),
                tint: try enumValue(fields["tint"], key: "tint", as: BlockTint.self),
                fontScale: try enumValue(fields["font_scale"], key: "font_scale", as: FontScale.self),
                align: try enumValue(fields["align"], key: "align", as: BlockAlign.self))
            return .setStyle(block: id, patch: patch)

        case "add_block":
            let after = try fields["after"].map { try block($0, key: "after", aliases: aliases) }
            let kind = try enumValue(fields["kind"], key: "kind", as: BlockKind.self) ?? .text
            guard addableKinds.contains(kind) else {
                throw ToolFailure(code: .invalidEnum, message: "add_block 不能建 `\(kind.rawValue)`",
                                  hint: "kind 只能是 text / webSummary / docSummary")
            }
            let title = try string(fields["title"], key: "title", required: false)
            if let title, title.count > maxTitleChars {
                throw ToolFailure(code: .textTooLong, message: "title \(title.count) 字，上限 \(maxTitleChars)", hint: nil)
            }
            let text = try string(fields["text"], key: "text", required: true) ?? ""
            try checkTextBudget(text, replacing: 0, in: snapshot)
            guard let sourceValue = fields["source"] else {
                throw ToolFailure(code: .missingField, message: "缺 `source`",
                                  hint: "写 {\"url\":\"…\"} 或 {\"path\":\"…\"}，没有来源就显式写 null")
            }
            let source = try sourceSpec(sourceValue, gate: sourceGate)
            return .addBlock(after: after, kind: kind, title: title, text: text, source: source)

        case "delete_block":
            let id = try block(fields["block"], key: "block", aliases: aliases)
            guard deletedSoFar < maxDeletePerTurn else {
                throw ToolFailure(code: .budgetExceeded, message: "一轮最多删 \(maxDeletePerTurn) 块",
                                  hint: "删块不可逆感强，分两轮说")
            }
            return .deleteBlock(block: id)

        case "add_relation":
            let from = try block(fields["from"], key: "from", aliases: aliases)
            let to = try block(fields["to"], key: "to", aliases: aliases)
            guard from != to else {
                throw ToolFailure(code: .relationSelf, message: "关系两头不能是同一块（\(alias(from, aliases))）",
                                  hint: "换另一个端点")
            }
            let label = try enumValue(fields["label"], key: "label", as: RelationLabel.self, required: true)!
            guard !snapshot.hasRelation(from: from, to: to, label: label) else {
                throw ToolFailure(code: .relationDuplicate,
                                  message: "\(alias(from, aliases))→\(alias(to, aliases)) 的『\(label.chineseName)』已经有了",
                                  hint: "换标签或换端点")
            }
            return .addRelation(from: from, to: to, label: label)

        case "remove_relation":
            let from = try block(fields["from"], key: "from", aliases: aliases)
            let to = try block(fields["to"], key: "to", aliases: aliases)
            let label = try enumValue(fields["label"], key: "label", as: RelationLabel.self, required: true)!
            guard snapshot.hasRelation(from: from, to: to, label: label) else {
                throw ToolFailure(code: .relationMissing,
                                  message: "\(alias(from, aliases))→\(alias(to, aliases)) 没有『\(label.chineseName)』这条关系",
                                  hint: "对照摘要里的关系列表")
            }
            return .removeRelation(from: from, to: to, label: label)

        default:
            throw ToolFailure(code: .unknownType, message: "不认识的 type `\(type)`", hint: nil)
        }
    }

    // MARK: 字段

    private static func checkFields(_ fields: [String: JSONValue], allowed: Set<String>, type: String) throws {
        for key in fields.keys.sorted() where !allowed.contains(key) {
            throw ToolFailure(code: .unknownField,
                              message: "type=\(type) 不认识字段 `\(key)`",
                              hint: "它只接受：\(allowed.sorted().joined(separator: ", "))；位置/尺寸由本地排版，不要给 frame/x/y")
        }
    }

    private static func block(_ value: JSONValue?, key: String, aliases: CanvasAliasTable) throws -> BlockID {
        guard let value else {
            throw ToolFailure(code: .missingField, message: "缺 `\(key)`", hint: "写摘要里的 bN")
        }
        guard let name = value.stringValue else {
            throw ToolFailure(code: .wrongType, message: "`\(key)` 要是字符串（如 \"b3\"）", hint: nil)
        }
        guard let id = aliases.id(for: name) else {
            throw ToolFailure(code: .unknownBlock, message: "没有 `\(name)` 这个块",
                              hint: "只能用摘要里出现过的 bN")
        }
        return id
    }

    private static func string(_ value: JSONValue?, key: String, required: Bool) throws -> String? {
        guard let value, !value.isNull else {
            if required {
                throw ToolFailure(code: .missingField, message: "缺 `\(key)`", hint: nil)
            }
            return nil
        }
        guard let text = value.stringValue else {
            throw ToolFailure(code: .wrongType, message: "`\(key)` 要是字符串", hint: nil)
        }
        return text
    }

    private static func enumValue<T: RawRepresentable & CaseIterable>(
        _ value: JSONValue?, key: String, as type: T.Type, required: Bool = false
    ) throws -> T? where T.RawValue == String {
        let allowed = T.allCases.map(\.rawValue)
        guard let value, !value.isNull else {
            if required {
                throw ToolFailure(code: .missingField, message: "缺 `\(key)`",
                                  hint: "只能是 \(allowed.joined(separator: " / "))")
            }
            return nil
        }
        guard let raw = value.stringValue else {
            throw ToolFailure(code: .wrongType, message: "`\(key)` 要是字符串", hint: nil)
        }
        guard let parsed = T(rawValue: raw) else {
            throw ToolFailure(code: .invalidEnum, message: "`\(key)` 的取值 `\(raw)` 不认识",
                              hint: "只能是 \(allowed.joined(separator: " / "))")
        }
        return parsed
    }

    private static func checkTextBudget(_ text: String, replacing oldChars: Int, in snapshot: CanvasSnapshot) throws {
        guard text.count <= CanvasDraft.maxSectionChars else {
            throw ToolFailure(code: .textTooLong,
                              message: "正文 \(text.count) 字，超过 \(CanvasDraft.maxSectionChars) 字",
                              hint: "删到 \(CanvasDraft.maxSectionChars) 字以内（一块 = 一个论断）；要说的多就 add_block 再起一块")
        }
        let total = snapshot.totalChars - oldChars + text.count
        guard total <= CanvasDraft.maxBodyChars else {
            throw ToolFailure(code: .bodyTooLong,
                              message: "改完全张 \(total) 字，超过总预算 \(CanvasDraft.maxBodyChars) 字",
                              hint: "先删或缩短别的块，再写这一块")
        }
    }

    /// `source`：`{"url": "…"}` / `{"path": "…"}` / `null`；多键或缺键都拒。
    /// url 过 `UrlGuard`、path 过 `PathGate`（模型不能借 source 把内网地址/根外文件带进画布）。
    static func sourceSpec(_ value: JSONValue, gate: PathGate? = nil) throws -> SourceSpec? {
        if value.isNull { return nil }
        guard let object = value.objectValue else {
            throw ToolFailure(code: .wrongType, message: "`source` 要是对象或 null",
                              hint: "写 {\"url\":\"…\"} / {\"path\":\"…\"} / null")
        }
        let keys = Set(object.keys)
        if keys == ["url"], let url = object["url"]?.stringValue, !url.isEmpty {
            do {
                _ = try UrlGuard.validate(url)
            } catch let error as UrlGuardError {
                switch error {
                case .internalHost, .credentials:
                    throw ToolFailure(code: .outsideRoot, message: error.message,
                                      hint: "只记公开 http(s) 链接：内网地址或带账密的网址不外发也不入画布")
                default:
                    throw ToolFailure(code: .wrongType, message: error.message,
                                      hint: "写完整的 http(s) 公开页面地址，或改用 {\"path\":\"…\"} / null")
                }
            }
            return .url(url)
        }
        if keys == ["path"], let path = object["path"]?.stringValue, !path.isEmpty {
            guard let gate else {
                throw ToolFailure(code: .outsideRoot,
                                  message: "`\(path)` 不在这次授权的位置里（只能引用用户给过的位置或其子目录）",
                                  hint: "本轮没给文件来源时不要写 path；改用 null 或不写来源")
            }
            do {
                _ = try gate.resolve(path)
            } catch let error as PathGateError {
                throw ToolFailure(code: error.code, message: error.errorDescription ?? "路径不可读",
                                  hint: "只能引用用户给过的文件；不要换写法重试")
            }
            return .path(path)
        }
        throw ToolFailure(code: .wrongType, message: "`source` 只接受 {\"url\":\"…\"} 或 {\"path\":\"…\"} 或 null",
                          hint: "二选一，不要两个都给")
    }

    private static func alias(_ id: BlockID, _ aliases: CanvasAliasTable) -> String {
        aliases.alias(for: id) ?? id.description
    }
}

extension RelationLabel {
    /// 摘要里给模型看的中文标签（与界面一致）
    public var chineseName: String {
        switch self {
        case .supports: return "支持"
        case .cites: return "引用"
        case .contrasts: return "对比"
        case .extends: return "延伸"
        }
    }
}
