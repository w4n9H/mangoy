import AppKit
import SwiftUI
import MangoYCore

/// 画布底部的**唯一入口**（P2 §6.1）：一条输入条，URL / 文档 / 长文 / 主题都从这里进。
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

    private var parsedInput: ParsedInput {
        let hasBlocks = !model.blocks.isEmpty
        return InputParser.parse(text, context: ParseContext(
            canvas: hasBlocks ? model.selectedCanvas?.raw : nil,
            selectedBlock: hasBlocks && model.selection.count == 1 ? model.selection.first?.raw : nil))
    }

    /// 识别结果（P2a §2 标签三段式）：新建走四分支，编辑走「改这张 / 改选中的块」+ 来源
    private var classifiedLabel: String {
        let parsed = parsedInput
        if case .new = parsed.scope { return InputClassifier.classify(text).label }
        let sources = parsed.sources.map(\.label).joined(separator: "+")
        let base: String
        if case .block = parsed.scope { base = "改选中的块" } else { base = "改这张" }
        return sources.isEmpty ? base : "\(base) · \(sources)"
    }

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
        .animation(.easeInOut(duration: 0.15), value: session.isRunning)
        .animation(.easeInOut(duration: 0.15), value: session.hasKey)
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

    // MARK: - 展开态

    private var inputBar: some View {
        HStack(spacing: 8) {
            Button { showFilePicker = true } label: {
                Image(systemName: "paperclip").font(.system(size: 13))
            }
            .buttonStyle(.borderless)
            .help("选一个 .md / .txt 文档")

            TextField(placeholder, text: $text, axis: .vertical)
                .textFieldStyle(.plain)
                .font(.system(size: 13))
                .lineLimit(1...3)
                .focused($focused)
                .disabled(!session.hasKey)
                .onSubmit(send)

            if !text.isEmpty {
                // 识别结果常显：判错了用户要能立刻看懂"它把什么当成什么"
                Text(classifiedLabel)
                    .font(.system(size: 10))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(Color.secondary.opacity(0.14)))
                    .foregroundStyle(.secondary)
            }

            modelChip
            thinkingChip

            if session.hasKey {
                Button(action: send) {
                    Image(systemName: "arrow.up.circle.fill")
                        .font(.system(size: 18))
                        .foregroundStyle(canSend ? Color.accentColor : Color.secondary.opacity(0.5))
                }
                .buttonStyle(.borderless)
                .disabled(!canSend)
                .help("生成（↩）")
            } else {
                // 占位文字说"先去设置"，这里就给一个真能去的按钮（§6.1）
                Button { openSettings() } label: {
                    Image(systemName: "key.fill")
                        .font(.system(size: 14))
                        .foregroundStyle(Color.accentColor)
                }
                .buttonStyle(.borderless)
                .help("打开设置填 DeepSeek API Key（⌘,）")
            }
        }
        .padding(.horizontal, 12)
        .frame(minHeight: 44)
        .frame(maxWidth: 720)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.quaternary, lineWidth: 0.5))
        .shadow(color: .black.opacity(0.10), radius: 14, y: 4)
        .padding(.horizontal, 24)
        .onAppear { focused = session.hasKey }
        .onTapGesture {
            if session.hasKey { focused = true } else { openSettings() }
        }
    }

    private var runningBar: some View {
        HStack(spacing: 10) {
            ProgressView().controlSize(.small)
            Text((session.isEditing ? "改画布中" : "生成中")
                 + (session.inputLabel.isEmpty ? "" : " · \(session.inputLabel)"))
                .font(.system(size: 12))
            Text(currentStepText)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Text("画布暂时只读")
                .font(.system(size: 10))
                .foregroundStyle(.tertiary)
                .fixedSize()
            Spacer(minLength: 8)
            Button("停止") { session.cancel() }
                .buttonStyle(.borderless)
                .font(.system(size: 12))
                .keyboardShortcut(.cancelAction)
        }
        .padding(.horizontal, 14)
        .frame(height: 44)
        .frame(maxWidth: 520)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.quaternary, lineWidth: 0.5))
        .shadow(color: .black.opacity(0.10), radius: 14, y: 4)
    }

    // MARK: - chips

    private var modelChip: some View {
        Menu {
            ForEach(DeepSeekClient.Model.allCases, id: \.self) { item in
                Button {
                    session.model = item
                } label: {
                    if session.model == item {
                        Label(item.displayName, systemImage: "checkmark")
                    } else {
                        Text(item.displayName)
                    }
                }
            }
        } label: {
            chip(session.model == .flash ? "Flash" : "V4 Pro")
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("模型：Flash 便宜快，Pro 贵 4.4 倍（影响规划与成稿两次调用）")
    }

    private var thinkingChip: some View {
        Menu {
            ForEach(ThinkingLevel.allCases, id: \.self) { level in
                Button {
                    session.thinking = level
                } label: {
                    if session.thinking == level {
                        Label("思考\(level.displayName)", systemImage: "checkmark")
                    } else {
                        Text("思考\(level.displayName)")
                    }
                }
            }
        } label: {
            chip("思考\(session.thinking.displayName)")
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("思考越强越慢越贵；关闭后不给 reasoning")
    }

    private func chip(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 11))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(Capsule().fill(Color.secondary.opacity(0.10)))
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
        session.run(raw, model: model)
    }
}
