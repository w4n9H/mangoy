import SwiftUI

/// P6.3 §5.1：快捷键的单一来源。菜单 `.keyboardShortcut` 与「快捷键一览」都从这张表取，
/// 避免文案与实现漂移。无 `key` 的条目只做展示（局部手势 / 输入框内按键）。
enum ShortcutID: String, CaseIterable {
    case settings
    case shortcutsHelp
    case undo
    case redo
    case newCanvas
    case duplicateCanvas
    case modeCanvas
    case modeGraph
    case modeSearch
    case globalSearch
    case fit
    case zoom100
    case shareCanvas
    case exportCanvas
    case findInCanvas
    case toggleInspector
    case group
    case ungroup
    case deleteSelection
    case newBlock
    case selectAll
    case copy
    case cut
    case paste
    case inputSubmit
    case inputCancel
    case askSubmit
    case searchOpen
    case searchMove
    case searchBack
    case spacePan
    case marqueeSelect
    case wheelZoom
    case doubleClickBlank
}

struct ShortcutItem: Identifiable, Equatable {
    enum Group: String, CaseIterable {
        case general = "通用"
        case canvas = "画布"
        case block = "块"
        case input = "输入条"
        case search = "搜索与提问"
    }

    let id: ShortcutID
    let group: Group
    let title: String
    let display: String
    let key: KeyEquivalent?
    let modifiers: EventModifiers

    init(_ id: ShortcutID, group: Group, title: String, display: String,
         key: KeyEquivalent? = nil, modifiers: EventModifiers = []) {
        self.id = id
        self.group = group
        self.title = title
        self.display = display
        self.key = key
        self.modifiers = modifiers
    }
}

enum ShortcutCatalog {
    static let all: [ShortcutItem] = [
        // 通用
        ShortcutItem(.settings, group: .general, title: "打开设置", display: "⌘,", key: ",", modifiers: .command),
        ShortcutItem(.shortcutsHelp, group: .general, title: "快捷键一览", display: "⌘/", key: "/", modifiers: .command),
        ShortcutItem(.undo, group: .general, title: "撤销", display: "⌘Z", key: "z", modifiers: .command),
        ShortcutItem(.redo, group: .general, title: "重做", display: "⇧⌘Z", key: "z", modifiers: [.command, .shift]),

        // 画布
        ShortcutItem(.newCanvas, group: .canvas, title: "新建画布", display: "⌘N", key: "n", modifiers: .command),
        ShortcutItem(.duplicateCanvas, group: .canvas, title: "复制画布", display: "⌘D", key: "d", modifiers: .command),
        ShortcutItem(.modeCanvas, group: .canvas, title: "切到画布", display: "⌃1", key: "1", modifiers: .control),
        ShortcutItem(.modeGraph, group: .canvas, title: "切到图谱", display: "⌃2", key: "2", modifiers: .control),
        ShortcutItem(.modeSearch, group: .canvas, title: "切到搜索", display: "⌃3", key: "3", modifiers: .control),
        ShortcutItem(.globalSearch, group: .canvas, title: "搜索所有画布", display: "⇧⌘F", key: "f", modifiers: [.command, .shift]),
        ShortcutItem(.fit, group: .canvas, title: "适应内容", display: "⌘0", key: "0", modifiers: .command),
        ShortcutItem(.zoom100, group: .canvas, title: "回到 100%", display: "⌘1", key: "1", modifiers: .command),
        ShortcutItem(.shareCanvas, group: .canvas, title: "分享画布图片", display: "⇧⌘E", key: "e", modifiers: [.command, .shift]),
        ShortcutItem(.exportCanvas, group: .canvas, title: "导出画布图片…", display: "⌥⌘E", key: "e", modifiers: [.command, .option]),
        ShortcutItem(.findInCanvas, group: .canvas, title: "在画布内查找", display: "⌘F", key: "f", modifiers: .command),
        ShortcutItem(.toggleInspector, group: .canvas, title: "展开 / 收起右栏", display: "⌥⌘I", key: "i", modifiers: [.command, .option]),
        ShortcutItem(.group, group: .canvas, title: "编组", display: "⌘G", key: "g", modifiers: .command),
        ShortcutItem(.ungroup, group: .canvas, title: "解组", display: "⇧⌘G", key: "g", modifiers: [.command, .shift]),
        ShortcutItem(.deleteSelection, group: .canvas, title: "删除选中块", display: "⌫", key: .delete, modifiers: []),
        ShortcutItem(.spacePan, group: .canvas, title: "拖动画布空白平移", display: "拖动空白"),
        ShortcutItem(.marqueeSelect, group: .canvas, title: "框选块（⇧ 追加）", display: "⌥ + 拖动"),
        ShortcutItem(.wheelZoom, group: .canvas, title: "滚轮平移 / ⌘ 滚轮缩放", display: "滚轮 / ⌘ + 滚轮"),
        ShortcutItem(.doubleClickBlank, group: .canvas, title: "在空白处新建块", display: "双击空白"),

        // 块
        ShortcutItem(.newBlock, group: .block, title: "新建文本块", display: "⇧⌘T", key: "t", modifiers: [.command, .shift]),
        ShortcutItem(.selectAll, group: .block, title: "全选块", display: "⌘A", key: "a", modifiers: .command),
        ShortcutItem(.copy, group: .block, title: "拷贝正文", display: "⌘C", key: "c", modifiers: .command),
        ShortcutItem(.cut, group: .block, title: "剪切", display: "⌘X", key: "x", modifiers: .command),
        ShortcutItem(.paste, group: .block, title: "粘贴", display: "⌘V", key: "v", modifiers: .command),

        // 输入条
        ShortcutItem(.inputSubmit, group: .input, title: "提交到 Agent", display: "↩"),
        ShortcutItem(.inputCancel, group: .input, title: "取消 / 清空输入", display: "Esc"),

        // 搜索与提问
        ShortcutItem(.askSubmit, group: .search, title: "提交提问", display: "↩（⇧↩ 换行）"),
        ShortcutItem(.searchOpen, group: .search, title: "打开当前结果", display: "↩"),
        ShortcutItem(.searchMove, group: .search, title: "上下移动结果光标", display: "↑ / ↓"),
        ShortcutItem(.searchBack, group: .search, title: "清空 / 返回画布", display: "Esc"),
    ]

    private static let index: [ShortcutID: ShortcutItem] = {
        var map: [ShortcutID: ShortcutItem] = [:]
        for item in all { map[item.id] = item }
        return map
    }()

    static func item(_ id: ShortcutID) -> ShortcutItem {
        index[id] ?? ShortcutItem(id, group: .general, title: id.rawValue, display: "")
    }

    static func display(_ id: ShortcutID) -> String {
        item(id).display
    }

    /// 菜单绑定用的键位（仅 `key != nil` 的条目参与冲突检查）
    static var boundItems: [ShortcutItem] {
        all.filter { $0.key != nil }
    }

    /// P6.3 §7.1：键位不得重复（启动时 DEBUG 断言）
    static func verifyUniqueBindings() {
        var seen: [String: ShortcutID] = [:]
        for item in boundItems {
            guard let key = item.key else { continue }
            let signature = "\(key.character)|\(item.modifiers.rawValue)"
            if let existing = seen[signature] {
                preconditionFailure("快捷键冲突：\(item.id.rawValue) 与 \(existing.rawValue) 都是 \(item.display)")
            }
            seen[signature] = item.id
        }
    }
}

extension View {
    /// 用单一来源绑定菜单快捷键。
    func catalogShortcut(_ id: ShortcutID) -> some View {
        let item = ShortcutCatalog.item(id)
        return keyboardShortcut(item.key ?? .clear, modifiers: item.modifiers)
    }
}

/// 快捷键一览浮层（帮助 → 快捷键一览 / ⌘/）。
struct ShortcutCheatSheet: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("快捷键一览")
                    .font(MangoType.title)
                    .foregroundStyle(MangoTheme.textPrimary)
                Spacer()
                Button("关闭") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .fixedSize()
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)
            MangoDivider()
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    ForEach(ShortcutItem.Group.allCases, id: \.self) { group in
                        let items = ShortcutCatalog.all.filter { $0.group == group }
                        if !items.isEmpty {
                            VStack(alignment: .leading, spacing: 8) {
                                Text(group.rawValue)
                                    .font(MangoType.section)
                                    .foregroundStyle(MangoTheme.textPrimary)
                                VStack(spacing: 0) {
                                    ForEach(items) { item in
                                        HStack(spacing: 12) {
                                            Text(item.title)
                                                .font(MangoType.body)
                                                .foregroundStyle(MangoTheme.textSecondary)
                                            Spacer(minLength: 12)
                                            Text(item.display)
                                                .font(MangoType.mono(11))
                                                .foregroundStyle(MangoTheme.textPrimary)
                                                .padding(.horizontal, 6)
                                                .padding(.vertical, 2)
                                                .background(
                                                    RoundedRectangle(cornerRadius: MangoTheme.Radius.sm, style: .continuous)
                                                        .fill(MangoTheme.inputWell)
                                                )
                                                .overlay(
                                                    RoundedRectangle(cornerRadius: MangoTheme.Radius.sm, style: .continuous)
                                                        .strokeBorder(MangoTheme.border, lineWidth: MangoTheme.Metric.hairline)
                                                )
                                        }
                                        .padding(.vertical, 6)
                                        if item.id != items.last?.id {
                                            MangoDivider()
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 16)
            }
            MangoDivider()
            Text("菜单栏「帮助 → 快捷键一览」或 ⌘/ 随时打开；块内编辑时 ⌘A / ⌘C / ⌘V / ⌘Z 让位给输入框，设置窗 / 搜索框里的 ⌘A / ⌘C / ⌘V 也优先作用于文本。")
                .font(MangoType.meta)
                .foregroundStyle(MangoTheme.textTertiary)
                .padding(.horizontal, 20)
                .padding(.vertical, 10)
        }
        .frame(width: 520, height: 580)
        .background(MangoTheme.bgBase)
    }
}
