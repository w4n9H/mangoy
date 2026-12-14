import SwiftUI

struct RootView: View {
    @EnvironmentObject private var model: WorkspaceModel

    var body: some View {
        HStack(spacing: 0) {
            LibraryPane()
                .frame(width: 240)
            Divider()
            CanvasPane()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .overlay(alignment: .topTrailing) { inspectorToggle }
            if model.inspectorVisible {
                Divider()
                InspectorPane()
                    .frame(width: 248)
                    .transition(.move(edge: .trailing).combined(with: .opacity))
            }
        }
        .frame(minWidth: 1180, minHeight: 760)
        .alert(
            "操作被拒绝",
            isPresented: Binding(
                get: { model.errorMessage != nil },
                set: { if !$0 { model.errorMessage = nil } }
            )
        ) {
            Button("知道了") { model.errorMessage = nil }
        } message: {
            Text(model.errorMessage ?? "")
        }
    }

    private var inspectorToggle: some View {
        Button {
            withAnimation(.easeInOut(duration: 0.18)) { model.inspectorVisible.toggle() }
        } label: {
            Image(systemName: model.inspectorVisible ? "sidebar.right" : "sidebar.leading")
                .font(.system(size: 12))
                .frame(width: 26, height: 26)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 7))
        }
        .buttonStyle(.plain)
        .help(model.inspectorVisible ? "收起右栏（⌥⌘I）" : "展开右栏（⌥⌘I）")
        .padding(10)
    }
}
