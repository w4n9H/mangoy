import AppKit
import SwiftUI
import MangoYCore

/// P4 §6：全局搜索面。只做检索清单（带画布名与片段），不做问答、不做推荐；
/// 无结果就明说没有，索引坏了就明说并给重建。
struct SearchPane: View {
    @EnvironmentObject private var model: WorkspaceModel
    @FocusState private var queryFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            // P6 §3.5 C：居中阅读列（maxWidth 720），窄窗时贴边留 20 padding
            VStack(alignment: .leading, spacing: 0) {
                tabSwitcher
                if model.searchTab == .search {
                    searchBar
                } else {
                    askBar
                }
                scopeBar
                MangoDivider()
                content
            }
            .padding(.horizontal, 20)
            .frame(maxWidth: 720)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(MangoTheme.bgBase)
        .onAppear { queryFocused = true }
        .onChange(of: model.searchFocusToken) { _, _ in queryFocused = true }
        .onChange(of: model.searchTab) { _, _ in queryFocused = true }
        .onMoveCommand { direction in
            guard model.searchTab == .search else { return }
            switch direction {
            case .up: model.moveSearchCursor(-1)
            case .down: model.moveSearchCursor(1)
            default: break
            }
        }
        .onExitCommand {
            if model.searchTab == .ask {
                if model.askQuestion.isEmpty {
                    model.setMode(.canvas)
                } else {
                    model.askQuestion = ""
                    model.resetAsk()
                }
            } else if model.searchQuery.isEmpty {
                model.setMode(.canvas)
            } else {
                model.searchQuery = ""
                model.refreshSearch()
            }
        }
    }

    // MARK: - 顶部

    private var tabSwitcher: some View {
        HStack(spacing: 2) {
            ForEach(SearchTab.allCases) { tab in
                let active = model.searchTab == tab
                Button {
                    model.searchTab = tab
                } label: {
                    Text(tab.label)
                        .font(MangoType.ui)
                        .foregroundStyle(active ? MangoTheme.accentAction : MangoTheme.textSecondary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(
                            Capsule().fill(active ? MangoTheme.accentSoft : Color.clear)
                        )
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .help(tab == .search ? "按关键词搜索画布与块" : "向库里提问，回答只依据库内内容")
            }
        }
        .padding(2)
        .background(Capsule().fill(MangoTheme.inputWell))
        .overlay(Capsule().strokeBorder(MangoTheme.border, lineWidth: MangoTheme.Metric.hairline))
        .padding(.top, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var searchBar: some View {
        HStack(spacing: 7) {
            Image(systemName: "magnifyingglass")
                .font(MangoType.ui)
                .foregroundStyle(MangoTheme.textTertiary)
            TextField("搜索画布标题、标签和块正文", text: Binding(
                get: { model.searchQuery },
                set: { model.searchQuery = $0; model.scheduleSearch() }
            ))
            .textFieldStyle(.plain)
            .font(MangoType.reading)
            .foregroundStyle(MangoTheme.textPrimary)
            .focused($queryFocused)
            .onSubmit { model.openSearchHit() }
            if !model.searchQuery.isEmpty {
                Button {
                    model.searchQuery = ""
                    model.refreshSearch()
                } label: {
                    Image(systemName: "xmark.circle.fill").font(MangoType.meta)
                }
                .buttonStyle(.plain)
                .foregroundStyle(MangoTheme.textMuted)
                .help("清空搜索")
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 40)
        .background(RoundedRectangle(cornerRadius: MangoTheme.Radius.lg, style: .continuous)
            .fill(MangoTheme.surface))
        .overlay(RoundedRectangle(cornerRadius: MangoTheme.Radius.lg, style: .continuous)
            .strokeBorder(queryFocused ? MangoTheme.accent.opacity(0.30) : MangoTheme.border,
                          lineWidth: queryFocused ? 2 : MangoTheme.Metric.hairline))
        .padding(.top, 8)
        .padding(.bottom, 8)
    }

    private var askBar: some View {
        let canSubmit = !model.askQuestion.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !model.isAskInProgress
        return HStack(alignment: .bottom, spacing: 7) {
            Image(systemName: "text.magnifyingglass")
                .font(MangoType.ui)
                .foregroundStyle(MangoTheme.textTertiary)
                .padding(.bottom, 3)
            TextField("问这个库：例如“我写过哪些关于证据回链的原则？”",
                      text: $model.askQuestion, axis: .vertical)
                .textFieldStyle(.plain)
                .font(MangoType.reading)
                .foregroundStyle(MangoTheme.textPrimary)
                .lineLimit(1...4)
                .focused($queryFocused)
                .disabled(model.isAskInProgress)
                .onKeyPress { press in
                    guard press.key == .return else { return .ignored }
                    if press.modifiers.contains(.command) {
                        model.submitAsk()
                        return .handled
                    }
                    return .ignored
                }
            if !model.askQuestion.isEmpty && !model.isAskInProgress {
                Button {
                    model.askQuestion = ""
                    model.resetAsk()
                } label: {
                    Image(systemName: "xmark.circle.fill").font(MangoType.meta)
                }
                .buttonStyle(.plain)
                .foregroundStyle(MangoTheme.textMuted)
                .help("清空提问（Esc）")
                .padding(.bottom, 2)
            }
            Button {
                model.submitAsk()
            } label: {
                Image(systemName: "arrow.up")
                    .font(MangoType.ui)
                    .foregroundStyle(canSubmit ? MangoTheme.onAccent : MangoTheme.textMuted)
                    .frame(width: 28, height: 28)
                    .background(Circle().fill(canSubmit ? MangoTheme.accentAction : MangoTheme.inputWell))
            }
            .buttonStyle(.plain)
            .disabled(!canSubmit)
            .help("提交提问（⌘↵）")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(RoundedRectangle(cornerRadius: MangoTheme.Radius.lg, style: .continuous)
            .fill(MangoTheme.surface))
        .overlay(RoundedRectangle(cornerRadius: MangoTheme.Radius.lg, style: .continuous)
            .strokeBorder(queryFocused ? MangoTheme.accent.opacity(0.30) : MangoTheme.border,
                          lineWidth: queryFocused ? 2 : MangoTheme.Metric.hairline))
        .padding(.top, 8)
        .padding(.bottom, 8)
    }

    private var scopeBar: some View {
        HStack(spacing: 8) {
            Toggle(isOn: Binding(
                get: { model.searchIncludeArchived },
                set: { model.setSearchIncludeArchived($0) }
            )) {
                Text("含归档").font(MangoType.meta).foregroundStyle(MangoTheme.textSecondary)
            }
            .toggleStyle(.checkbox)

            let options = model.searchTagOptions()
            if !options.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 5) {
                        ForEach(options, id: \.tag.id) { option in
                            tagChip(option.tag, count: option.count)
                        }
                    }
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.bottom, 8)
    }

    private func tagChip(_ tag: Tag, count: Int) -> some View {
        let selected = model.searchTag == tag.id
        return Button {
            model.toggleSearchTag(tag.id)
        } label: {
            Text("\(tag.name) \(count)")
                .font(MangoType.meta)
                .monospacedDigit()
                .padding(.horizontal, 8)
                .frame(height: 22)
                .background(
                    Capsule().fill(selected ? MangoTheme.accentSoft : MangoTheme.inputWell)
                )
                .overlay(
                    Capsule().strokeBorder(selected ? MangoTheme.accent : Color.clear,
                                           lineWidth: MangoTheme.Metric.hairline)
                )
                .foregroundStyle(selected ? MangoTheme.accentAction : MangoTheme.textSecondary)
        }
        .buttonStyle(.plain)
        .help(selected ? "点击取消标签筛选" : "只看带这个标签的画布")
    }

    // MARK: - 状态与结果

    @ViewBuilder
    private var content: some View {
        if case .broken(let reason) = model.searchStatus {
            brokenView(reason)
        } else if model.searchTab == .ask {
            AskResultView()
        } else {
            searchContent
        }
    }

    @ViewBuilder
    private var searchContent: some View {
        let keyword = model.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        if keyword.isEmpty {
            introView
        } else if model.searchHits.isEmpty {
            noResultView(keyword)
        } else {
            resultList
        }
    }

    private var resultList: some View {
        VStack(spacing: 0) {
            HStack {
                let canvasCount = Set(model.searchHits.map(\.canvas)).count
                Text(summaryText(canvasCount: canvasCount))
                    .font(MangoType.meta)
                    .foregroundStyle(MangoTheme.textSecondary)
                Spacer()
                Text("↑↓ 选择 · ↩ 打开")
                    .font(MangoType.micro)
                    .foregroundStyle(MangoTheme.textTertiary)
            }
            .padding(.vertical, 8)

            ScrollView {
                LazyVStack(spacing: 4) {
                    ForEach(Array(model.searchHits.enumerated()), id: \.element) { index, hit in
                        resultRow(hit, index: index)
                    }
                }
                .padding(.bottom, 16)
            }
        }
    }

    private func summaryText(canvasCount: Int) -> String {
        var text = "在 \(canvasCount) 张画布中找到 \(model.searchTotal) 条"
        if model.searchTotal > model.searchHits.count {
            text += "（显示前 \(model.searchHits.count) 条，加个词缩小范围）"
        }
        if let tag = model.searchTag, let name = model.store.state.tags[tag]?.name {
            text += " · 标签「\(name)」"
        }
        if model.searchIncludeArchived { text += " · 含归档" }
        return text
    }

    private func resultRow(_ hit: BlockHit, index: Int) -> some View {
        let selected = index == model.searchCursor
        let canvasTitle = model.store.canvas(hit.canvas)?.title ?? "（画布已删除）"
        return Button {
            model.openSearchHit(at: index)
        } label: {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 5) {
                    Image(systemName: "rectangle.on.rectangle")
                        .font(MangoType.micro)
                        .foregroundStyle(MangoTheme.textTertiary)
                    Text(canvasTitle)
                        .font(MangoType.meta)
                        .foregroundStyle(MangoTheme.textTertiary)
                        .lineLimit(1)
                    if let title = hit.title, !title.isEmpty {
                        Text("· \(title)")
                            .font(MangoType.meta)
                            .foregroundStyle(MangoTheme.textTertiary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
                Text(Self.snippet(hit))
                    .font(MangoType.uiRegular)
                    .foregroundStyle(MangoTheme.textPrimary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
            }
            .padding(.vertical, 8)
            .padding(.horizontal, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: MangoTheme.Radius.md)
                    .fill(selected ? MangoTheme.selected : MangoTheme.surface)
            )
            .overlay(
                RoundedRectangle(cornerRadius: MangoTheme.Radius.md)
                    .strokeBorder(selected ? MangoTheme.accent.opacity(0.35) : MangoTheme.border,
                                  lineWidth: MangoTheme.Metric.hairline)
            )
            .overlay(alignment: .leading) {
                if selected {
                    RoundedRectangle(cornerRadius: 1.5)
                        .fill(MangoTheme.accent)
                        .frame(width: 3, height: 20)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            if hovering { model.searchCursor = index }
        }
    }

    /// 片段：命中位置前后各留约 28 字；命中词用强调色加粗，其余 `…` 收尾。
    private static func snippet(_ hit: BlockHit) -> AttributedString {
        let body = hit.body
        guard !body.isEmpty else { return AttributedString("（没有正文）") }
        let ns = body as NSString
        let window = 28
        var start = 0
        var length = min(ns.length, 96)
        if let range = hit.range, range.lowerBound < ns.length {
            start = max(0, range.lowerBound - window)
            let end = min(ns.length, range.upperBound + window)
            length = max(0, end - start)
        }
        let slice = ns.substring(with: NSRange(location: start, length: length))
        let prefix = start > 0 ? "…" : ""
        let suffix = start + length < ns.length ? "…" : ""
        let string = prefix + slice + suffix

        let result = NSMutableAttributedString(
            string: string,
            attributes: [
                .font: NSFont.systemFont(ofSize: 13),
                .foregroundColor: NSColor(MangoTheme.textPrimary),
            ]
        )
        if let range = hit.range {
            let location = range.lowerBound - start + prefix.utf16.count
            let mapped = NSRange(location: location, length: range.count)
            if mapped.location >= 0, mapped.location + mapped.length <= (string as NSString).length {
                result.addAttributes([
                    .font: NSFont.systemFont(ofSize: 13, weight: .semibold),
                    .foregroundColor: NSColor(MangoTheme.accentAction),
                    .backgroundColor: NSColor(MangoTheme.accentSoft),
                ], range: mapped)
            }
        }
        return AttributedString(result)
    }

    private var introView: some View {
        VStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(MangoType.title)
                .foregroundStyle(MangoTheme.textTertiary)
            Text("搜索画布标题、标签和块正文")
                .font(MangoType.section)
                .foregroundStyle(MangoTheme.textPrimary)
            Text("当前范围：\(model.searchIncludeArchived ? "含归档画布" : "全部非归档画布") · 已收录 \(model.indexedBlockCount) 个块")
                .font(MangoType.meta)
                .foregroundStyle(MangoTheme.textSecondary)
                .monospacedDigit()
            Text("⌘⇧F 随时回到这里")
                .font(MangoType.meta)
                .foregroundStyle(MangoTheme.textTertiary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func noResultView(_ keyword: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("没有找到与「\(keyword)」相关的内容")
                .font(MangoType.title)
                .foregroundStyle(MangoTheme.textPrimary)
            Text("· 试试更短的词")
                .font(MangoType.meta)
                .foregroundStyle(MangoTheme.textSecondary)
            if let tag = model.searchTag, let name = model.store.state.tags[tag]?.name {
                Button("去掉标签「\(name)」筛选") {
                    model.toggleSearchTag(tag)
                }
                .buttonStyle(.link)
                .font(MangoType.meta)
                .tint(MangoTheme.accentAction)
            }
            if !model.searchIncludeArchived {
                Text("· 归档画布未参与搜索")
                    .font(MangoType.meta)
                    .foregroundStyle(MangoTheme.textSecondary)
            }
        }
        .padding(.top, 24)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func brokenView(_ reason: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "exclamationmark.triangle")
                    .foregroundStyle(MangoTheme.warning)
                Text("本地索引坏了，画布都还能开")
                    .font(MangoType.section)
                    .foregroundStyle(MangoTheme.textPrimary)
            }
            Text(reason)
                .font(MangoType.meta)
                .foregroundStyle(MangoTheme.textSecondary)
                .textSelection(.enabled)
            Button(model.searchRebuilding ? "正在重建…" : "重建索引") {
                model.rebuildSearchIndex()
            }
            .disabled(model.searchRebuilding)
            Text("索引是派生数据，会从画布内容重新生成，不动画布本身。")
                .font(MangoType.meta)
                .foregroundStyle(MangoTheme.textTertiary)
        }
        .padding(.top, 20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}
