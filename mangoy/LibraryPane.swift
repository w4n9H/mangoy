import SwiftUI
import MangoYCore

/// 左栏：画布库。P1.4 补齐搜索、重命名、复制、归档/恢复、永久删除。
struct LibraryPane: View {
    @EnvironmentObject private var model: WorkspaceModel
    @State private var search = ""
    @State private var showArchived = false
    @State private var renaming: CanvasID?
    @State private var renameText = ""
    @State private var pendingDelete: CanvasModel?
    @State private var renamingTag: Tag?
    @State private var tagRenameText = ""
    @State private var hoveredCanvas: CanvasID?

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Text("画布")
                    .font(MangoType.title)
                    .foregroundStyle(MangoTheme.textPrimary)
                Text("\(model.store.canvases(includingArchived: true).count)")
                    .font(MangoType.meta)
                    .foregroundStyle(MangoTheme.textTertiary)
                    .monospacedDigit()
                Spacer()
                Button {
                    model.newCanvas()
                } label: {
                    Image(systemName: "plus")
                        .font(MangoType.ui)
                        .foregroundStyle(MangoTheme.textSecondary)
                        .frame(width: 28, height: 28)
                        .contentShape(RoundedRectangle(cornerRadius: MangoTheme.Radius.md))
                }
                .buttonStyle(.plain)
                .help("新建画布（⌘N）")
            }
            .frame(height: 40)
            .padding(.horizontal, 12)

            searchField
                .padding(.horizontal, 12)
                .padding(.bottom, 8)

            Picker("", selection: $showArchived) {
                Text("全部").tag(false)
                Text("归档").tag(true)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .controlSize(.small)
            .padding(.horizontal, 12)
            .padding(.bottom, 8)

            // P4 §7：标签段（纯 UI 筛选，不写事件）
            let tagOptions = model.tagOptions()
            if !tagOptions.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text("标签")
                            .font(MangoType.metaMedium)
                            .foregroundStyle(MangoTheme.textTertiary)
                        if model.libraryTag != nil {
                            Button("全部") { model.libraryTag = nil }
                                .buttonStyle(.plain)
                                .font(MangoType.meta)
                                .foregroundStyle(MangoTheme.accentAction)
                        }
                        Spacer(minLength: 0)
                    }
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 4) {
                            ForEach(tagOptions, id: \.tag.id) { option in
                                libraryTagChip(option.tag, count: option.count)
                            }
                        }
                    }
                }
                .padding(.horizontal, 12)
                .padding(.bottom, 8)
            }

            Rectangle()
                .fill(MangoTheme.divider)
                .frame(height: MangoTheme.Metric.hairline)

            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(visibleCanvases) { canvas in
                        row(canvas)
                    }
                    if visibleCanvases.isEmpty {
                        EmptyStateView(
                            symbol: search.isEmpty ? "rectangle.stack" : "magnifyingglass",
                            title: search.isEmpty ? "还没有画布" : "没有匹配的画布",
                            detail: search.isEmpty
                                ? "先建一张画布，或把一段话贴进底部输入条"
                                : "换个关键词，或清空搜索看全部",
                            primaryTitle: search.isEmpty ? "新建画布" : "清空搜索",
                            primaryAction: {
                                if search.isEmpty { model.newCanvas() } else { search = "" }
                            },
                            compact: true
                        )
                        .frame(maxWidth: .infinity)
                        .padding(.top, 16)
                    }
                }
                .padding(8)
            }

            Spacer(minLength: 0)

            Rectangle()
                .fill(MangoTheme.divider)
                .frame(height: MangoTheme.Metric.hairline)
            HStack(spacing: 4) {
                bottomTab("图谱", systemImage: "circle.dashed", active: model.mode == .graph) {
                    model.setMode(.graph)
                }
                .help("知识图谱（⌃2）")
                bottomTab("全局搜索", systemImage: "magnifyingglass", active: model.mode == .search) {
                    model.openGlobalSearch()
                }
                .help("搜索所有画布（⌘⇧F）")
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
        }
        .background(MangoTheme.bgSidebar)
        .alert("重命名画布", isPresented: Binding(
            get: { renaming != nil },
            set: { if !$0 { renaming = nil } }
        )) {
            TextField("画布名称", text: $renameText)
            Button("取消", role: .cancel) { renaming = nil }
            Button("保存") {
                if let id = renaming { model.rename(id, to: renameText) }
                renaming = nil
            }
        }
        .confirmationDialog(
            "永久删除《\(pendingDelete?.title ?? "")》？",
            isPresented: Binding(
                get: { pendingDelete != nil },
                set: { if !$0 { pendingDelete = nil } }
            ),
            presenting: pendingDelete
        ) { canvas in
            Button("移到归档（可恢复）") {
                model.setArchived(canvas.id, true)
                pendingDelete = nil
            }
            Button("永久删除", role: .destructive) {
                model.deletePermanently(canvas.id)
                pendingDelete = nil
            }
            Button("取消", role: .cancel) { pendingDelete = nil }
        } message: { canvas in
            Text("永久删除会移除这张画布上的 \(model.store.blocks(in: canvas.id).count) 个内容块与全部关系，无法撤销。")
        }
        .alert("重命名标签", isPresented: Binding(
            get: { renamingTag != nil },
            set: { if !$0 { renamingTag = nil } }
        )) {
            TextField("标签名称", text: $tagRenameText)
            Button("取消", role: .cancel) { renamingTag = nil }
            Button("保存") {
                if let tag = renamingTag { model.renameTag(tag.id, to: tagRenameText) }
                renamingTag = nil
            }
        } message: {
            Text("重命名会同步更新所有使用该标签的画布；同名冲突会被拒绝。")
        }
    }

    // MARK: - 搜索

    private var searchField: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(MangoType.ui)
                .foregroundStyle(MangoTheme.textTertiary)
            TextField("搜索标题或标签", text: $search)
                .textFieldStyle(.plain)
                .font(MangoType.body)
                .foregroundStyle(MangoTheme.textPrimary)
            if !search.isEmpty {
                Button {
                    search = ""
                } label: {
                    Image(systemName: "xmark.circle.fill").font(MangoType.meta)
                }
                .buttonStyle(.plain)
                .foregroundStyle(MangoTheme.textMuted)
            }
        }
        .padding(.horizontal, 8)
        .frame(height: 30)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(MangoTheme.inputWell))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
            .strokeBorder(MangoTheme.border, lineWidth: MangoTheme.Metric.hairline))
    }

    private func bottomTab(_ title: String, systemImage: String, active: Bool,
                           action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: systemImage).font(MangoType.ui)
                Text(title).font(MangoType.ui)
            }
            .foregroundStyle(active ? MangoTheme.accentAction : MangoTheme.textSecondary)
            .frame(maxWidth: .infinity)
            .frame(height: 28)
            .background(RoundedRectangle(cornerRadius: MangoTheme.Radius.md)
                .fill(active ? MangoTheme.selected : Color.clear))
            .contentShape(RoundedRectangle(cornerRadius: MangoTheme.Radius.md))
        }
        .buttonStyle(.plain)
    }

    private func libraryTagChip(_ tag: Tag, count: Int) -> some View {
        let selected = model.libraryTag == tag.id
        return Button {
            model.libraryTag = selected ? nil : tag.id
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
        .help(selected ? "点击取消标签筛选" : "只显示带这个标签的画布")
        .contextMenu {
            Button("重命名…") {
                tagRenameText = tag.name
                renamingTag = tag
            }
            let others = allTags.filter { $0.id != tag.id }
            if !others.isEmpty {
                Menu("合并到…") {
                    ForEach(others) { target in
                        Button(target.name) {
                            model.mergeTag(tag.id, into: target.id)
                        }
                    }
                }
            }
        }
    }

    private var allTags: [Tag] {
        model.store.state.tags.values.sorted { $0.name < $1.name }
    }

    /// 命中范围：画布标题 + 标签名（块内容的全文检索要等 P4 的 FTS5）。
    private var visibleCanvases: [CanvasModel] {
        let keyword = search.trimmingCharacters(in: .whitespaces)
        return model.store.canvases(includingArchived: true)
            .filter { showArchived ? $0.archived : !$0.archived }
            .filter { canvas in
                if let tag = model.libraryTag, !model.store.tags(of: canvas.id).contains(where: { $0.id == tag }) {
                    return false
                }
                guard !keyword.isEmpty else { return true }
                if canvas.title.localizedCaseInsensitiveContains(keyword) { return true }
                return model.store.tags(of: canvas.id).contains {
                    $0.name.localizedCaseInsensitiveContains(keyword)
                }
            }
    }

    private func row(_ canvas: CanvasModel) -> some View {
        let isSelected = model.selectedCanvas == canvas.id
        let count = model.store.blocks(in: canvas.id).count
        return Button {
            model.open(canvas.id)
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    Text(canvas.title)
                        .font(MangoType.body)
                        .foregroundStyle(MangoTheme.textPrimary)
                        .lineLimit(1)
                    if canvas.archived {
                        Image(systemName: "archivebox")
                            .font(MangoType.micro)
                            .foregroundStyle(MangoTheme.textTertiary)
                    }
                    Spacer(minLength: 0)
                }
                Text("\(count) 个内容块 · \(Self.relative(canvas.updatedAt))")
                    .font(MangoType.meta)
                    .foregroundStyle(MangoTheme.textTertiary)
                    .monospacedDigit()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 5)
            .padding(.horizontal, 8)
            .background(
                RoundedRectangle(cornerRadius: MangoTheme.Radius.md)
                    .fill(isSelected ? MangoTheme.selected
                          : (hoveredCanvas == canvas.id ? MangoTheme.hover : Color.clear))
            )
            .overlay(alignment: .leading) {
                if isSelected {
                    RoundedRectangle(cornerRadius: 1.5)
                        .fill(MangoTheme.accent)
                        .frame(width: 3, height: 18)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            hoveredCanvas = hovering ? canvas.id : nil
        }
        .contextMenu {
            Button("重命名…") {
                renameText = canvas.title
                renaming = canvas.id
            }
            Button("复制一份") { model.duplicate(canvas.id) }
            Divider()
            if canvas.archived {
                Button("取消归档") { model.setArchived(canvas.id, false) }
            } else {
                Button("移到归档") { model.setArchived(canvas.id, true) }
            }
            Button("删除…", role: .destructive) { pendingDelete = canvas }
        }
    }

    /// 中文短格式。系统 RelativeDateTimeFormatter 会输出 "in 0 sec." 这种英文未来时，混排很难看。
    private static func relative(_ date: Date) -> String {
        let seconds = Date().timeIntervalSince(date)
        if seconds < 60 { return "刚刚" }
        if seconds < 3_600 { return "\(Int(seconds / 60)) 分钟前" }
        if seconds < 86_400 { return "\(Int(seconds / 3_600)) 小时前" }
        if seconds < 604_800 { return "\(Int(seconds / 86_400)) 天前" }
        return date.formatted(.dateTime.month().day())
    }
}
