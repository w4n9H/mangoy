import SwiftUI

/// P1.1 占位：只证明 App target 能编、能起窗口。P1.3 换成三栏工作台。
struct ContentView: View {
    var body: some View {
        VStack(spacing: 8) {
            Text("mangoy")
                .font(.system(size: 20, weight: .medium))
            Text("骨架就位 · 三栏与画布在 P1.3")
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
