import AppKit
import SwiftUI
import MangoYCore

/// P5.2 §4.5：设置 → 开放服务（四张卡片 + 最近调用）。不含写能力开关（§9 #6 已拍板不做）。
struct ServiceSettingsPage: View {
    @EnvironmentObject private var model: WorkspaceModel

    var body: some View {
        ServiceSettingsContent(
            controller: model.serviceController,
            tags: model.store.state.tags.values.sorted { $0.name < $1.name }
        )
    }
}

private struct ServiceSettingsContent: View {
    @ObservedObject var controller: LocalServiceController
    let tags: [Tag]

    @State private var portText = ""
    @State private var showToken = false
    @State private var copied = false
    @State private var showClearConfirm = false
    @State private var expandedCalls: Set<UUID> = []

    private enum ReadMode: Hashable {
        case allActive
        case selectedTags
    }

    var body: some View {
        VStack(alignment: .leading, spacing: MangoTheme.Metric.settingsCardSpacing) {
            serviceCard
            if controller.state.isOn, let token = controller.token {
                tokenCard(token)
            }
            readScopeCard
            callsCard
        }
        .onAppear {
            portText = String(controller.config.port)
            controller.pruneMissingTags()
            #if DEBUG
            if ProcessInfo.processInfo.environment["MANGOY_SERVICE_SHOW_TOKEN"] == "1" {
                showToken = true
            }
            #endif
            Task { await controller.refreshCalls() }
        }
        .onChange(of: controller.config.port) { _, newValue in
            let current = Int(portText.trimmingCharacters(in: .whitespacesAndNewlines))
            if current != Int(newValue) { portText = String(newValue) }
        }
        .task {
            // 设置页开着时定时刷新最近调用（不打断主工作台）
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1.5))
                await controller.refreshCalls()
            }
        }
        .confirmationDialog("清空调用记录？", isPresented: $showClearConfirm) {
            Button("清空", role: .destructive) {
                Task {
                    await controller.clearCalls()
                    expandedCalls.removeAll()
                }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("只清空本机的调用记录，不影响画布与设置。")
        }
    }

    // MARK: - 卡片 1：本地知识服务

    private var serviceCard: some View {
        VStack(alignment: .leading, spacing: MangoTheme.Spacing.space3) {
            SettingsCardHeader(title: "本地知识服务",
                               detail: "仅本机访问，不开放到局域网或公网。")
            MangoDivider()
            HStack(spacing: 8) {
                Image(systemName: statusIcon)
                    .font(MangoType.ui)
                    .foregroundStyle(statusColor)
                Text(controller.statusText)
                    .font(MangoType.ui)
                    .foregroundStyle(statusColor)
                Spacer()
            }
            Text("服务只在本次运行期间开启，退出应用后停止；不会随 App 启动自动开启。")
                .font(MangoType.meta)
                .foregroundStyle(MangoTheme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            MangoDivider()
            settingsRow(title: "开启本地服务",
                        detail: "默认关；开启后只监听 127.0.0.1，每次开启都会生成新口令，关闭即失效。") {
                Toggle("", isOn: Binding(
                    get: { controller.isOn },
                    set: { on in
                        if on { controller.turnOn() } else { controller.turnOff() }
                    }
                ))
                .toggleStyle(.switch)
                .labelsHidden()
                .fixedSize()
                .disabled(controller.state == .starting || (!controller.isOn && controller.readScopeIsEmpty))
            }
            MangoDivider()
            settingsRow(title: "端口",
                        detail: "1024–65535，默认 8787；运行中不可改。") {
                HStack(spacing: 8) {
                    TextField("8787", text: $portText)
                        .textFieldStyle(.plain)
                        .font(MangoType.body)
                        .padding(.horizontal, MangoTheme.Spacing.space2)
                        .frame(width: 76, height: MangoTheme.Metric.controlHeight)
                        .background(RoundedRectangle(cornerRadius: MangoTheme.Radius.sm, style: .continuous)
                            .fill(MangoTheme.inputWell))
                        .overlay(RoundedRectangle(cornerRadius: MangoTheme.Radius.sm, style: .continuous)
                            .strokeBorder(MangoTheme.border, lineWidth: MangoTheme.Metric.hairline))
                        .disabled(controller.isOn || controller.state == .starting)
                        .onSubmit { applyPort() }
                    Button("保存") { applyPort() }
                        .fixedSize()
                        .disabled(controller.isOn || controller.state == .starting)
                }
            }
            if let error = controller.configError {
                Text(error)
                    .font(MangoType.meta)
                    .foregroundStyle(MangoTheme.danger)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let notice = controller.tagCleanupNotice {
                Text(notice)
                    .font(MangoType.meta)
                    .foregroundStyle(MangoTheme.warning)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if case .failed(let message) = controller.state {
                Text(message)
                    .font(MangoType.meta)
                    .foregroundStyle(MangoTheme.danger)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if controller.readScopeIsEmpty {
                Text("先选至少一个标签（「允许读取」目前没有任何可用标签，开关已禁用）。")
                    .font(MangoType.meta)
                    .foregroundStyle(MangoTheme.warning)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .settingsCard()
    }

    private var statusIcon: String {
        switch controller.state {
        case .off: return "circle"
        case .starting: return "clock"
        case .running: return "checkmark.circle.fill"
        case .failed: return "exclamationmark.triangle.fill"
        }
    }

    private var statusColor: Color {
        switch controller.state {
        case .off: return MangoTheme.textTertiary
        case .starting: return MangoTheme.warning
        case .running: return MangoTheme.success
        case .failed: return MangoTheme.danger
        }
    }

    private func applyPort() {
        let trimmed = portText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let value = Int(trimmed) else {
            controller.reportConfigError("端口需在 1024–65535 之间")
            return
        }
        if controller.setPort(value) {
            portText = String(controller.config.port)
        }
    }

    // MARK: - 卡片 2：访问口令（仅运行中显示）

    private func tokenCard(_ token: ServiceToken) -> some View {
        VStack(alignment: .leading, spacing: MangoTheme.Spacing.space3) {
            SettingsCardHeader(title: "访问口令",
                               detail: "每次开启都会生成一个新口令，关闭服务或退出应用后失效。不要把它写进画布、会话或发给别人。")
            MangoDivider()
            settingsRow(title: "本次口令",
                        detail: "只存在内存；默认遮蔽，点「显示」才明文。旧口令在重新生成后立即失效。") {
                HStack(spacing: 8) {
                    Text(showToken ? token.value : String(repeating: "•", count: 16))
                        .font(MangoType.mono(12))
                        .foregroundStyle(showToken ? MangoTheme.textPrimary : MangoTheme.textTertiary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                        .frame(width: 190, alignment: .trailing)
                        .help(showToken ? token.value : "口令已遮蔽")
                    Button(showToken ? "隐藏" : "显示") { showToken.toggle() }
                        .fixedSize()
                    Button(copied ? "已复制" : "复制") { copy(token) }
                        .fixedSize()
                    Button("重新生成") {
                        controller.regenerateToken()
                        copied = false
                    }
                    .fixedSize()
                }
            }
        }
        .settingsCard()
    }

    private func copy(_ token: ServiceToken) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(token.value, forType: .string)
        copied = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            copied = false
        }
    }

    // MARK: - 卡片 3：允许读取

    private var readMode: ReadMode {
        if case .tags = controller.config.readScope { return .selectedTags }
        return .allActive
    }

    private var selectedTags: Set<TagID> {
        if case .tags(let ids) = controller.config.readScope { return Set(ids) }
        return []
    }

    private var readScopeCard: some View {
        VStack(alignment: .leading, spacing: MangoTheme.Spacing.space3) {
            SettingsCardHeader(title: "允许读取",
                               detail: "应用内搜索和提问读取同一套本地知识；这里只约束外部调用能读哪些画布。")
            MangoDivider()
            Picker("", selection: Binding(
                get: { readMode },
                set: { mode in
                    switch mode {
                    case .allActive:
                        controller.setReadScope(.allActive)
                    case .selectedTags:
                        if case .tags = controller.config.readScope { return }
                        controller.setReadScope(.tags([]))
                    }
                }
            )) {
                Text("全部非归档画布").tag(ReadMode.allActive)
                Text("仅指定标签").tag(ReadMode.selectedTags)
            }
            .pickerStyle(.radioGroup)
            .labelsHidden()

            if readMode == .selectedTags {
                if tags.isEmpty {
                    Text("先选至少一个标签（当前库里还没有标签）。")
                        .font(MangoType.meta)
                        .foregroundStyle(MangoTheme.warning)
                } else {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 96), alignment: .leading)],
                              alignment: .leading, spacing: 6) {
                        ForEach(tags) { tag in
                            tagChip(tag)
                        }
                    }
                    if selectedTags.isEmpty {
                        Text("先选至少一个标签，否则开关禁用。")
                            .font(MangoType.meta)
                            .foregroundStyle(MangoTheme.warning)
                    }
                }
            }
        }
        .settingsCard()
    }

    private func tagChip(_ tag: Tag) -> some View {
        let active = selectedTags.contains(tag.id)
        return Button {
            var next = selectedTags
            if next.contains(tag.id) { next.remove(tag.id) } else { next.insert(tag.id) }
            let ordered = tags.map(\.id).filter { next.contains($0) }
            controller.setReadScope(.tags(ordered))
        } label: {
            HStack(spacing: 4) {
                Image(systemName: active ? "checkmark.circle.fill" : "circle")
                    .font(MangoType.micro)
                Text(tag.name)
                    .font(MangoType.meta)
                    .lineLimit(1)
            }
            .foregroundStyle(active ? MangoTheme.accent : MangoTheme.textPrimary)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(
                Capsule().fill(active ? MangoTheme.accentSoft : MangoTheme.hover)
            )
        }
        .buttonStyle(.plain)
    }

    // MARK: - 卡片 4：最近调用

    private var callsCard: some View {
        VStack(alignment: .leading, spacing: MangoTheme.Spacing.space3) {
            HStack(alignment: .firstTextBaseline) {
                SettingsCardHeader(title: "最近调用",
                                   detail: "最多显示最近 50 条，倒序；只在本页展示，不打断主工作台。")
                Spacer()
                Button("清空记录") { showClearConfirm = true }
                    .fixedSize()
                    .tint(MangoTheme.danger)
                    .disabled(controller.calls.isEmpty)
            }
            MangoDivider()
            if controller.calls.isEmpty {
                EmptyStateView(
                    symbol: "tray",
                    title: "暂无调用记录",
                    detail: "客户端调用开放服务后，记录会列在这里",
                    compact: true
                )
                .frame(maxWidth: .infinity)
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(controller.calls) { call in
                        callRow(call)
                        if call.id != controller.calls.last?.id {
                            MangoDivider().padding(.vertical, 6)
                        }
                    }
                }
            }
            MangoDivider()
            Text("调用记录只存在本机 `~/.mangoy/service/calls.jsonl`，不记录访问口令。")
                .font(MangoType.meta)
                .foregroundStyle(MangoTheme.textTertiary)
                .textSelection(.enabled)
        }
        .settingsCard()
    }

    private func callRow(_ call: ServiceCall) -> some View {
        let isExpanded = expandedCalls.contains(call.id)
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Text(relativeTime(call.at))
                    .font(MangoType.meta.monospacedDigit())
                    .foregroundStyle(MangoTheme.textSecondary)
                    .frame(width: 56, alignment: .leading)
                    .help(absoluteTime(call.at))
                Text(call.client)
                    .font(MangoType.ui)
                    .lineLimit(1)
                    .truncationMode(.tail)
                badge(kindTitle(call.kind), color: MangoTheme.textTertiary)
                Text(call.scope)
                    .font(MangoType.uiRegular)
                    .foregroundStyle(MangoTheme.textSecondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 6)
                badge(outcomeTitle(call.outcome), color: outcomeColor(call.outcome))
                Button {
                    if isExpanded {
                        expandedCalls.remove(call.id)
                    } else {
                        expandedCalls.insert(call.id)
                    }
                } label: {
                    Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                        .font(MangoType.micro)
                        .foregroundStyle(MangoTheme.textSecondary)
                        .frame(width: 18, height: 18)
                }
                .buttonStyle(.plain)
                .help(isExpanded ? "收起" : "展开查询摘要与耗时")
            }
            if isExpanded {
                VStack(alignment: .leading, spacing: 3) {
                    Text("查询：\(call.query ?? "（未记录）")")
                        .font(MangoType.uiRegular)
                        .foregroundStyle(MangoTheme.textPrimary)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                    Text("结果：\(call.detail ?? "—") · 耗时 \(call.durationMS) ms")
                        .font(MangoType.meta.monospacedDigit())
                        .foregroundStyle(MangoTheme.textSecondary)
                        .textSelection(.enabled)
                }
                .padding(.top, 2)
                .padding(.leading, 64)
            }
        }
    }

    private func badge(_ text: String, color: Color) -> some View {
        Text(text)
            .font(MangoType.micro)
            .foregroundStyle(color)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Capsule().fill(color.opacity(0.12)))
            .fixedSize()
    }

    private func kindTitle(_ kind: ServiceCall.Kind) -> String {
        switch kind {
        case .search: return "搜索"
        case .ask: return "提问"
        case .health: return "健康检查"
        case .other: return "其他"
        }
    }

    private func outcomeTitle(_ outcome: ServiceCall.Outcome) -> String {
        switch outcome {
        case .ok: return "成功"
        case .refused: return "已拒答"
        case .denied: return "拒绝"
        case .failed: return "失败"
        }
    }

    private func outcomeColor(_ outcome: ServiceCall.Outcome) -> Color {
        switch outcome {
        case .ok: return MangoTheme.success
        case .refused: return MangoTheme.warning
        case .denied: return MangoTheme.danger
        case .failed: return MangoTheme.danger
        }
    }

    private func relativeTime(_ date: Date) -> String {
        let seconds = max(0, Int(Date().timeIntervalSince(date)))
        if seconds < 5 { return "刚刚" }
        if seconds < 60 { return "\(seconds) 秒前" }
        if seconds < 3600 { return "\(seconds / 60) 分钟前" }
        if seconds < 86400 { return "\(seconds / 3600) 小时前" }
        return "\(seconds / 86400) 天前"
    }

    private func absoluteTime(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return formatter.string(from: date)
    }
}
