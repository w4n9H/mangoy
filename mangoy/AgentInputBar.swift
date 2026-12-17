import AppKit
import SwiftUI
import MangoYCore

/// 画布底部的**唯一入口**（P2 §6.1）：一张输入卡，URL / 文档 / 长文 / 主题都从这里进。
///
/// 位置用 `overlay` 而不是布局的一部分：输入条出现/消失不能改变视口 ——
/// `fitToViewport` 按视口算，多占 60pt 就会把刚 fit 好的缩放重排掉。
struct AgentInputBar: View {
    @EnvironmentObject private var model: WorkspaceModel
    @EnvironmentObject private var session: AgentSession
    @Environment(\.openSettings) private var openSettings

    @State private var text = ""
    @State private var showFilePicker = false
    @FocusState private var focused: Bool

    private var editingCanvas: Bool { !model.blocks.isEmpty }

    private var placeholder: String {
        guard session.hasKey else { return "先去设置里填 DeepSeek API Key" }
        if editingCanvas {
            return "说一句想怎么改这张画布，或给一个新的链接 / 文件"
        }
        return "粘一个 URL、拖进 Markdown，或直接说想要什么"
    }

    var body: some View {
        Group {
            if session.isRunning {
                runningBar
            } else {
                inputBar
            }
        }
        .padding(.bottom, 16)
        .animation(MangoTheme.Motion.fast, value: session.isRunning)
        .animation(MangoTheme.Motion.fast, value: session.hasKey)
        .onChange(of: model.selectedCanvas) { _, _ in
            text = ""
        }
        // P3 §6.2：一轮失败/取消后，输入条为空就把原句填回来（用户新打了字就不覆盖）
        .onChange(of: session.refill?.id) { _, _ in
            guard let refill = session.refill else { return }
            if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                text = refill.text
                focused = true
            }
        }
        .fileImporter(isPresented: $showFilePicker,
                      allowedContentTypes: [.plainText, .text],
                      allowsMultipleSelection: false) { result in
            if case .success(let urls) = result, let url = urls.first {
                text = url.path
                send()
            }
        }
    }

    // MARK: - 输入卡（对齐 MangoX ChatComposer）

    private var inputBar: some View {
        VStack(alignment: .leading, spacing: 6) {
            TextField(placeholder, text: $text, axis: .vertical)
                .textFieldStyle(.plain)
                .font(MangoType.body)
                .foregroundStyle(MangoTheme.textPrimary)
                .lineLimit(3...6)
                .focused($focused)
                .disabled(!session.hasKey)
                .onSubmit(send)

            HStack(spacing: 4) {
                Button { showFilePicker = true } label: {
                    Image(systemName: "paperclip")
                        .font(.system(size: 12))
                        .foregroundStyle(MangoTheme.textSecondary)
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("选一个 .md / .txt 文档")

                Spacer(minLength: 8)

                AgentModelPicker(model: $session.model, thinking: $session.thinking)

                if session.hasKey {
                    Button(action: send) {
                        Image(systemName: "arrow.up")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(canSend ? MangoTheme.onAccent : MangoTheme.textMuted)
                            .frame(width: 30, height: 30)
                            .background(Circle().fill(canSend ? MangoTheme.accentAction : MangoTheme.inputWell))
                    }
                    .buttonStyle(.plain)
                    .disabled(!canSend)
                    .help("生成（↩）")
                } else {
                    // 占位文字说"先去设置"，这里就给一个真能去的按钮（§6.1）
                    Button { openSettings() } label: {
                        Image(systemName: "key.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(MangoTheme.accentAction)
                            .frame(width: 30, height: 30)
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .help("打开设置填 DeepSeek API Key（⌘,）")
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .frame(maxWidth: 720)
        .background(RoundedRectangle(cornerRadius: MangoTheme.Radius.composer, style: .continuous)
            .fill(MangoTheme.surface))
        .overlay(RoundedRectangle(cornerRadius: MangoTheme.Radius.composer, style: .continuous)
            .strokeBorder(focused ? MangoTheme.accent.opacity(0.30) : MangoTheme.border,
                          lineWidth: focused ? 2 : MangoTheme.Metric.hairline))
        .shadow(color: MangoTheme.shadowFloat,
                radius: MangoTheme.shadowFloatRadius,
                y: MangoTheme.shadowFloatY)
        .padding(.horizontal, 24)
        .onAppear { focused = session.hasKey }
        .onTapGesture {
            if session.hasKey { focused = true } else { openSettings() }
        }
    }

    private var runningBar: some View {
        HStack(spacing: 10) {
            ProgressView().controlSize(.small)
            Text(session.isEditing ? "改画布中" : "生成中")
                .font(MangoType.body)
                .foregroundStyle(MangoTheme.textPrimary)
            Text(currentStepText)
                .font(MangoType.meta)
                .foregroundStyle(MangoTheme.textSecondary)
                .lineLimit(1)
            Text("画布暂时只读")
                .font(MangoType.meta)
                .foregroundStyle(MangoTheme.textTertiary)
                .fixedSize()
            Spacer(minLength: 8)
            Button("停止") { session.cancel() }
                .buttonStyle(.borderless)
                .font(MangoType.ui)
                .foregroundStyle(MangoTheme.accentAction)
                .keyboardShortcut(.cancelAction)
        }
        .padding(.horizontal, 14)
        .frame(height: 44)
        .frame(maxWidth: 520)
        .background(RoundedRectangle(cornerRadius: MangoTheme.Radius.composer, style: .continuous)
            .fill(MangoTheme.surface))
        .overlay(RoundedRectangle(cornerRadius: MangoTheme.Radius.composer, style: .continuous)
            .strokeBorder(MangoTheme.border, lineWidth: MangoTheme.Metric.hairline))
        .shadow(color: MangoTheme.shadowFloat,
                radius: MangoTheme.shadowFloatRadius,
                y: MangoTheme.shadowFloatY)
    }

    // MARK: - 动作

    private var canSend: Bool {
        !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var currentStepText: String {
        session.currentActivity
    }

    private func send() {
        guard canSend else { return }
        let raw = text
        text = ""
        model.recordMetric(.inputSubmitted, source: "agent")
        session.run(raw, model: model)
    }
}
