import AppKit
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
        .frame(minWidth: 1100, minHeight: 720)
        #if DEBUG
        // 走查用：系统外观不能靠 osascript 切（没有自动化授权），用环境变量强制一次
        .preferredColorScheme(
            ProcessInfo.processInfo.environment["MANGOY_DEBUG_DARK"] == "1" ? .dark : nil
        )
        #endif
        .onAppear {
            // 设置里选的外观（`ui.appearance`）在启动时套一次；改的时候由设置页自己 apply。
            AppAppearance.applyCurrent()
            #if DEBUG
            // 从终端直接跑二进制时不会自动到前台（LaunchServices 不知道这个实例），走查截图全靠它
            NSApp.activate(ignoringOtherApps: true)
            #endif
        }
        .task {
            // P2.4 走查口子：`MANGOY_FAKE_DRAFT=1` 时用手写 draft 铺一张画布（不联网）
            guard FakeDraft.isEnabled else { return }
            try? await Task.sleep(for: .milliseconds(300))
            FakeDraft.installIfNeeded(model)
        }
        .overlay(alignment: .bottom) {
            Text(model.noticeMessage ?? " ")
                .font(.system(size: 11))
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(.thickMaterial, in: Capsule())
                .overlay(Capsule().strokeBorder(.quaternary, lineWidth: 0.5))
                .shadow(color: .black.opacity(0.12), radius: 10, y: 3)
                .padding(.bottom, 16)
                .opacity(model.noticeMessage == nil ? 0 : 1)
                .animation(.easeInOut(duration: 0.18), value: model.noticeMessage)
                .allowsHitTesting(false)
        }
        .alert(
            "注意",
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
