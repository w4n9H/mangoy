import SwiftUI
import MangoYCore

/// P5.1 §3.4：库内问答参数的内存态 + 落盘。设置页与 `WorkspaceModel` 共用同一个实例：
/// 页面改动 → clamp → 原子写盘 → 下一次提问 / `/v1/ask` 取新快照（进行中的请求不受影响）。
@MainActor
final class RAGSettingsModel: ObservableObject {
    @Published private(set) var config: RAGConfig
    /// 写盘失败只提示不丢内存值（页面显示一行黄字）
    @Published private(set) var saveError: String?

    private let store: RAGConfigStore

    init(store: RAGConfigStore = RAGConfigStore()) {
        self.store = store
        self.config = store.load()
    }

    func update(_ transform: (inout RAGConfig) -> Void) {
        var next = config
        transform(&next)
        next = next.clamped()
        guard next != config else { return }
        config = next
        persist()
    }

    func resetToDefaults() {
        guard config != .default else { return }
        config = .default
        persist()
    }

    private func persist() {
        do {
            try store.save(config)
            saveError = nil
        } catch {
            saveError = "设置没写进磁盘：\(error.localizedDescription)"
        }
    }
}

/// 设置 → 库内问答：四张卡片 + 恢复默认 + 脚注。
struct RAGSettingsPage: View {
    @EnvironmentObject private var model: WorkspaceModel

    var body: some View {
        RAGSettingsContent(rag: model.ragSettings)
    }
}

private struct RAGSettingsContent: View {
    @ObservedObject var rag: RAGSettingsModel

    var body: some View {
        VStack(alignment: .leading, spacing: MangoTheme.Metric.settingsCardSpacing) {
            modelCard
            retrievalCard
            evidenceCard
            gateCard
            footer
        }
    }

    // MARK: - 1. 模型

    private var modelCard: some View {
        VStack(alignment: .leading, spacing: MangoTheme.Spacing.space3) {
            SettingsCardHeader(title: "模型",
                               detail: "两者共用已配置的 DeepSeek 密钥；修改后下一次提问生效。")
            MangoDivider()
            settingsRow(title: "回答模型", detail: "决定最终回答与冲突整理用的模型（默认 Flash）。") {
                Picker("", selection: binding(\.answerModel)) {
                    ForEach(DeepSeekClient.Model.allCases, id: \.rawValue) { item in
                        Text(item.displayName).tag(item.rawValue)
                    }
                }
                .pickerStyle(.menu)
                .labelsHidden()
                .fixedSize()
            }
            MangoDivider()
            settingsRow(title: "相关性筛选模型", detail: "对候选段落打相关分/拒答的裁判，默认 Flash。") {
                Picker("", selection: binding(\.gateModel)) {
                    ForEach(DeepSeekClient.Model.allCases, id: \.rawValue) { item in
                        Text(item.displayName).tag(item.rawValue)
                    }
                }
                .pickerStyle(.menu)
                .labelsHidden()
                .fixedSize()
            }
            MangoDivider()
            settingsRow(title: "回答思考强度", detail: "关 = 默认；调高更慢更贵，只在难题上打开。") {
                Picker("", selection: binding(\.answerThinking)) {
                    ForEach(ThinkingLevel.allCases, id: \.rawValue) { level in
                        Text(level.displayName).tag(level)
                    }
                }
                .pickerStyle(.menu)
                .labelsHidden()
                .fixedSize()
            }
        }
        .settingsCard()
    }

    // MARK: - 2. 检索

    private var retrievalCard: some View {
        VStack(alignment: .leading, spacing: MangoTheme.Spacing.space3) {
            SettingsCardHeader(title: "检索",
                               detail: "先按关键词召回候选段落池，再交给相关性筛选；候选池不直接进回答。")
            MangoDivider()
            settingsRow(title: "召回候选数",
                        detail: "每次提问最多送裁的候选段落数（8–50，默认 24；裁判单次最多看 24 条）。") {
                Stepper(value: binding(\.recallLimit), in: RAGConfig.recallLimitRange) {
                    Text("\(rag.config.recallLimit) 段")
                        .font(MangoType.meta)
                        .monospacedDigit()
                }
                .fixedSize()
            }
            MangoDivider()
            settingsRow(title: "单画布候选上限",
                        detail: "同一张画布最多贡献几段，防一张画布刷满候选池（1–10，默认 4）。") {
                Stepper(value: binding(\.perCanvasLimit), in: RAGConfig.perCanvasLimitRange) {
                    Text("\(rag.config.perCanvasLimit) 块")
                        .font(MangoType.meta)
                        .monospacedDigit()
                }
                .fixedSize()
            }
            Text("纯关键词召回：问题词以 OR 组合后按 bm25 排序；范围随搜索面顶部范围条。")
                .font(MangoType.meta)
                .foregroundStyle(MangoTheme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .settingsCard()
    }

    // MARK: - 3. 证据

    private var evidenceCard: some View {
        VStack(alignment: .leading, spacing: MangoTheme.Spacing.space3) {
            SettingsCardHeader(title: "证据",
                               detail: "按筛选分数从高到低装满为止，放不下的候选不进回答。")
            MangoDivider()
            settingsRow(title: "最多证据段数",
                        detail: "进回答 prompt 的证据上限（1–24，默认 12，且不超过召回候选数）。") {
                Stepper(value: binding(\.evidenceMaxSegments),
                        in: RAGConfig.evidenceMaxSegmentsRange) {
                    Text("\(rag.config.evidenceMaxSegments) 段")
                        .font(MangoType.meta)
                        .monospacedDigit()
                }
                .fixedSize()
            }
            MangoDivider()
            settingsRow(title: "证据总字数上限",
                        detail: "证据正文合计字数上限（1000–20000，默认 6000；单段超长按 1200 字窗口截断）。") {
                Stepper(value: binding(\.evidenceMaxChars),
                        in: RAGConfig.evidenceMaxCharsRange, step: 500) {
                    Text("\(rag.config.evidenceMaxChars) 字")
                        .font(MangoType.meta)
                        .monospacedDigit()
                }
                .fixedSize()
            }
        }
        .settingsCard()
    }

    // MARK: - 4. 相关性筛选

    private var gateCard: some View {
        VStack(alignment: .leading, spacing: MangoTheme.Spacing.space3) {
            SettingsCardHeader(title: "相关性筛选",
                               detail: "分数 ≥ 阈值且被判相关的候选才进回答；调高更严、更易拒答；关闭后所有候选直接进回答（仅调试用）。")
            MangoDivider()
            settingsRow(title: "启用相关性筛选",
                        detail: "默认开。关闭时不调裁判、候选全部视为通过，不推荐日常使用。") {
                Toggle("", isOn: binding(\.gateEnabled))
                    .toggleStyle(.switch)
                    .labelsHidden()
                    .fixedSize()
            }
            MangoDivider()
            settingsRow(title: "相关性阈值",
                        detail: "0–10 分制（默认 6）。低于阈值的候选不进回答。") {
                Stepper(value: binding(\.gateThreshold), in: RAGConfig.gateThresholdRange) {
                    Text("\(rag.config.gateThreshold) 分")
                        .font(MangoType.meta)
                        .monospacedDigit()
                }
                .disabled(!rag.config.gateEnabled)
                .fixedSize()
            }
            Text("候选池最多 \(rag.config.recallLimit) 段 → 筛选后最多 \(rag.config.evidenceMaxSegments) 段 / \(rag.config.evidenceMaxChars) 字进回答")
                .font(MangoType.meta)
                .foregroundStyle(MangoTheme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .settingsCard()
    }

    // MARK: - 底部

    private var footer: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                Button("恢复默认设置") { rag.resetToDefaults() }
                    .fixedSize()
                if let error = rag.saveError {
                    Text(error)
                        .font(MangoType.meta)
                        .foregroundStyle(MangoTheme.warning)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Text("配置只存在本机 `~/.mangoy/rag/config.json`，不改动画布事件流。")
                .font(MangoType.meta)
                .foregroundStyle(MangoTheme.textTertiary)
        }
    }

    private func binding<T>(_ keyPath: WritableKeyPath<RAGConfig, T>) -> Binding<T> {
        Binding(
            get: { rag.config[keyPath: keyPath] },
            set: { value in rag.update { $0[keyPath: keyPath] = value } }
        )
    }
}
