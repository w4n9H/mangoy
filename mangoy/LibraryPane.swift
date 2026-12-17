import SwiftUI
import MangoYCore

/// 左栏：画布库。P1.4 补齐搜索、重命名、复制、归档/恢复、永久删除。
struct LibraryPane: View {
    @EnvironmentObject private var model: WorkspaceModel
    @Environment(\.openSettings) private var openSettings
    @State private var search = ""
    @State private var showArchived = false
    @State private var renaming: CanvasID?
    @State private var renameText = ""
    @State private var pendingDelete: CanvasModel?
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

            Rectangle()
                .fill(MangoTheme.divider)
                .frame(height: MangoTheme.Metric.hairline)

            ScrollView {
                LazyVStack(spacing: 3) {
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
            HStack(spacing: 0) {
                Spacer()
                Button {
                    openSettings()
                } label: {
                    Image(systemName: "gearshape")
                        .font(MangoType.ui)
                        .foregroundStyle(MangoTheme.textSecondary)
                        .frame(width: 28, height: 28)
                        .contentShape(RoundedRectangle(cornerRadius: MangoTheme.Radius.md))
                }
                .buttonStyle(.plain)
                .help("设置（⌘,）")
            }
            .padding(.horizontal, 10)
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

    /// 命中范围：画布标题 + 标签名（块内容的全文检索要等 P4 的 FTS5）。
    private var visibleCanvases: [CanvasModel] {
        let keyword = search.trimmingCharacters(in: .whitespaces)
        return model.store.canvases(includingArchived: true)
            .filter { showArchived ? $0.archived : !$0.archived }
            .filter { canvas in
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
        let tags = model.store.tags(of: canvas.id)
        let hovered = hoveredCanvas == canvas.id
        return HStack(spacing: 2) {
            Button {
                model.open(canvas.id)
            } label: {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 4) {
                        Text(canvas.title)
                            .font(MangoType.body)
                            .fontWeight(.medium)
                            .foregroundStyle(MangoTheme.textPrimary)
                            .lineLimit(1)
                        if canvas.archived {
                            Image(systemName: "archivebox")
                                .font(MangoType.micro)
                                .foregroundStyle(MangoTheme.textMuted)
                        }
                    }
                    HStack(spacing: 8) {
                        metaStat("square.stack", "\(count)", help: "\(count) 个内容块")
                        if !tags.isEmpty {
                            metaStat("tag", "\(tags.count)", help: "\(tags.count) 个标签")
                        }
                        metaStat("clock", Self.relative(canvas.updatedAt),
                                 help: "更新于 \(Self.relative(canvas.updatedAt))")
                        Spacer(minLength: 0)
                    }
                    .foregroundStyle(MangoTheme.textMuted)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Menu {
                rowMenu(canvas)
            } label: {
                Image(systemName: "ellipsis")
                    .font(MangoType.ui)
                    .foregroundStyle(hovered ? MangoTheme.textPrimary : MangoTheme.textSecondary)
                    .frame(width: 24, height: 24)
                    .background(RoundedRectangle(cornerRadius: 6)
                        .fill(hovered ? MangoTheme.hover : Color.clear))
                    .contentShape(Rectangle())
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .opacity(isSelected || hovered ? 1 : 0)
            .allowsHitTesting(isSelected || hovered)
            .help("更多操作")
        }
        .padding(.vertical, 8)
        .padding(.leading, 10)
        .padding(.trailing, 4)
        .background(
            RoundedRectangle(cornerRadius: MangoTheme.Radius.md)
                .fill(isSelected ? MangoTheme.selected
                      : (hovered ? MangoTheme.hover : Color.clear))
        )
        .overlay(alignment: .leading) {
            if isSelected {
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(MangoTheme.accent)
                    .frame(width: 3, height: 20)
            }
        }
        .onHover { hovering in
            hoveredCanvas = hovering ? canvas.id : nil
        }
        .contextMenu {
            rowMenu(canvas)
        }
    }

    /// 列表行里的统计项：小图标 + 数字/时间，悬浮给文字说明（不占版面）
    private func metaStat(_ symbol: String, _ text: String, help: String) -> some View {
        HStack(spacing: 3) {
            Image(systemName: symbol)
                .font(MangoType.micro)
            Text(text)
                .font(MangoType.meta)
                .monospacedDigit()
        }
        .help(help)
    }

    @ViewBuilder
    private func rowMenu(_ canvas: CanvasModel) -> some View {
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
