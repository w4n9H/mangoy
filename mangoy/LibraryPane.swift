import SwiftUI
import MangoYCore

/// 左栏：画布库。P1.4 补搜索/复制/归档，这里先给"能看、能建、能切"。
struct LibraryPane: View {
    @EnvironmentObject private var model: WorkspaceModel

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Text("画布")
                    .font(.system(size: 13, weight: .medium))
                Spacer()
                Button {
                    model.newCanvas()
                } label: {
                    Image(systemName: "plus")
                }
                .buttonStyle(.borderless)
                .help("新建画布（⌘N）")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)

            Divider()

            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(model.store.canvases()) { canvas in
                        row(canvas)
                    }
                    if model.store.canvases().isEmpty {
                        Text("还没有画布")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .padding(.top, 24)
                    }
                }
                .padding(8)
            }

            Spacer(minLength: 0)

            Divider()
            HStack(spacing: 6) {
                Image(systemName: "circle.dashed")
                    .font(.system(size: 11))
                Text("图谱 · P4 开放")
                    .font(.system(size: 11))
                Spacer()
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 11))
                Text("搜索 · P4")
                    .font(.system(size: 11))
            }
            .foregroundStyle(.tertiary)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
        }
        .background(.regularMaterial)
    }

    private func row(_ canvas: CanvasModel) -> some View {
        let isSelected = model.selectedCanvas == canvas.id
        let count = model.store.blocks(in: canvas.id).count
        return Button {
            model.open(canvas.id)
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(canvas.title)
                    .font(.system(size: 13))
                    .lineLimit(1)
                Text("\(count) 个内容块 · \(canvas.size.width == CanvasDefaults.size.width ? "默认尺寸" : "自定义")")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 6)
            .padding(.horizontal, 8)
            .background(
                RoundedRectangle(cornerRadius: 6)
                    .fill(isSelected ? Color.accentColor.opacity(0.16) : .clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
