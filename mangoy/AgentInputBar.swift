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
    @State private var composing = false
    @State private var showFilePicker = false
    @FocusState private var focused: Bool

    private var classified: AgentInput {
        InputClassifier.classify(text)
    }

    var body: some View {
        Group {
            if session.isRunning {
                runningBar
            } else if model.blocks.isEmpty || composing {
                inputBar
            } else {
                newCapsule
            }
        }
        .padding(.bottom, 16)
        .animation(.easeInOut(duration: 0.15), value: session.isRunning)
        .animation(.easeInOut(duration: 0.15), value: composing)
        .animation(.easeInOut(duration: 0.15), value: session.hasKey)
        .onChange(of: model.selectedCanvas) { _, _ in
            // 换画布就收起：不然输入条会跟着跑到别的画布上，看起来像"在原地图改"
            composing = false
            text = ""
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

            TextField(session.hasKey ? "粘一个 URL、拖进 Markdown，或直接说想要什么"
                                     : "先去设置里填 DeepSeek API Key",
                      text: $text, axis: .vertical)
                .textFieldStyle(.plain)
                .font(.system(size: 13))
                .lineLimit(1...3)
                .focused($focused)
                .disabled(!session.hasKey)
                .onSubmit(send)
                .onExitCommand { composing = false }

            if !text.isEmpty {
                // 识别结果常显：判错了用户要能立刻看懂"它把什么当成什么"
                Text(classified.label)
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
            if session.hasKey { composing = true; focused = true } else { openSettings() }
        }
    }

    private var runningBar: some View {
        HStack(spacing: 10) {
            ProgressView().controlSize(.small)
            Text(session.inputLabel.isEmpty ? "生成中" : "生成中 · \(session.inputLabel)")
                .font(.system(size: 12))
            Text(currentStepText)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .lineLimit(1)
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

    /// 非空画布上只剩这个胶囊：语义上"输入永远是新建一张"（§5.1），
    /// 不给"在原地追加"的错觉（P2 只写新画布）
    private var newCapsule: some View {
        HStack {
            Spacer()
            Button {
                model.newCanvas()
                composing = true
                focused = true
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "sparkles").font(.system(size: 11))
                    Text("新建").font(.system(size: 12))
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(.regularMaterial, in: Capsule())
                .overlay(Capsule().strokeBorder(.quaternary, lineWidth: 0.5))
            }
            .buttonStyle(.plain)
            .help("新建一张画布，然后用一条输入生成内容")
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 44) // 让开右下角的缩放条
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
        guard let step = session.steps.first(where: { $0.state == .running }) else { return "" }
        return "\(step.title)…"
    }

    private func send() {
        guard canSend else { return }
        let raw = text
        text = ""
        composing = false
        session.run(raw, model: model)
    }
}
