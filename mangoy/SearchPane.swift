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
        return HStack(alignment: .center, spacing: 7) {
            Image(systemName: "text.magnifyingglass")
                .font(MangoType.ui)
                .foregroundStyle(MangoTheme.textTertiary)
            TextField("问这个库：例如“我写过哪些关于证据回链的原则？”",
                      text: $model.askQuestion, axis: .vertical)
                .textFieldStyle(.plain)
                .font(MangoType.reading)
                .foregroundStyle(MangoTheme.textPrimary)
                .lineLimit(1...4)
                .fixedSize(horizontal: false, vertical: true)
                .focused($queryFocused)
                .disabled(model.isAskInProgress)
                .onKeyPress { press in
                    guard press.key == .return else { return .ignored }
                    // ↵ 直接提交；⇧↵ / ⌥↵ 换行
                    if press.modifiers.contains(.shift) || press.modifiers.contains(.option) {
                        return .ignored
                    }
                    let trimmed = model.askQuestion.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmed.isEmpty, !model.isAskInProgress else { return .handled }
                    model.submitAsk()
                    return .handled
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
            .help("提交提问（↵，⇧↵ 换行）")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: MangoTheme.Radius.lg, style: .continuous)
            .fill(MangoTheme.surface))
        .overlay(RoundedRectangle(cornerRadius: MangoTheme.Radius.lg, style: .continuous)
            .strokeBorder(queryFocused ? MangoTheme.accent.opacity(0.30) : MangoTheme.border,
                          lineWidth: queryFocused ? 2 : MangoTheme.Metric.hairline))
        .padding(.top, 8)
        .padding(.bottom, 8)
    }

    private var scopeBar: some View {
        let archivedCount = model.store.canvases(includingArchived: true).filter(\.archived).count
        let includeArchived = model.searchIncludeArchived
        return HStack(spacing: 8) {
            Button {
                model.setSearchIncludeArchived(!includeArchived)
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: includeArchived ? "archivebox.fill" : "archivebox")
                        .font(MangoType.micro)
                    Text("含归档")
                        .font(MangoType.meta)
                    if archivedCount > 0 {
                        Text("\(archivedCount)")
                            .font(MangoType.micro)
                            .monospacedDigit()
                            .opacity(0.75)
                    }
                }
                .padding(.horizontal, 9)
                .frame(height: 22)
                .background(
                    Capsule().fill(includeArchived ? MangoTheme.accentSoft : MangoTheme.inputWell)
                )
                .overlay(
                    Capsule().strokeBorder(includeArchived ? MangoTheme.accent : MangoTheme.border,
                                           lineWidth: MangoTheme.Metric.hairline)
                )
                .foregroundStyle(includeArchived ? MangoTheme.accentAction : MangoTheme.textSecondary)
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .help(includeArchived ? "当前已包含归档画布，点击只看未归档"
                                  : (archivedCount > 0 ? "点击把 \(archivedCount) 张归档画布也纳入搜索"
                                                       : "当前没有归档画布"))
            Spacer(minLength: 0)
            Text("已收录 \(model.indexedBlockCount) 个块")
                .font(MangoType.micro)
                .foregroundStyle(MangoTheme.textTertiary)
                .monospacedDigit()
        }
        .padding(.bottom, 8)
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
        EmptyStateView(
            symbol: "magnifyingglass",
            title: "搜索画布标题、标签和块正文",
            detail: "当前范围：\(model.searchIncludeArchived ? "含归档画布" : "全部非归档画布") · 已收录 \(model.indexedBlockCount) 个块",
            hint: "输入关键词开始搜索 · ⌘⇧F 随时回到这里"
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func noResultView(_ keyword: String) -> some View {
        var tagName: String?
        if let tag = model.searchTag, let name = model.store.state.tags[tag]?.name {
            tagName = name
        }
        return EmptyStateView(
            symbol: "magnifyingglass",
            title: "没有找到与「\(keyword)」相关的内容",
            detail: "试试更短的词，或调整范围",
            primaryTitle: "清空搜索",
            primaryAction: {
                model.searchQuery = ""
                model.refreshSearch()
            },
            secondaryTitle: tagName.map { "去掉标签「\($0)」筛选" },
            secondaryAction: tagName == nil ? nil : {
                if let tag = model.searchTag { model.toggleSearchTag(tag) }
            },
            hint: model.searchIncludeArchived ? nil : "归档画布未参与搜索"
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func brokenView(_ reason: String) -> some View {
        EmptyStateView(
            symbol: "exclamationmark.triangle",
            title: "本地索引坏了，画布都还能开",
            detail: reason,
            primaryTitle: model.searchRebuilding ? "正在重建…" : "重建索引",
            primaryAction: { model.rebuildSearchIndex() },
            primaryDisabled: model.searchRebuilding,
            hint: "索引是派生数据，会从画布内容重新生成，不动画布本身。"
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
