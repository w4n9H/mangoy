import SwiftUI
import MangoYCore

/// 「模型」分类页：DeepSeek 的 key 与连通性。
///
/// 卡片/行的度量在 `SettingsView.swift`（`settingsCard()` / `settingsRow()`，抄 MangoX），
/// 这一页只管内容 —— 外壳（分类栏、窗口尺寸、窗题）也在那边。
///
/// 模型与思考强度**不在这里**：P2 §6.1 定在画布下方输入条的两个 chip 上。
/// 也不设「默认模型 / 默认思考强度」—— 输入条（P2.5）才是消费方，先摆一个拨了没反应的开关就是假控件。
struct AgentSettingsPage: View {
    @StateObject private var state = DeepSeekSettingsModel()

    private var draftEmpty: Bool {
        state.keyDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: MangoTheme.Metric.settingsCardSpacing) {
            keyCard
            notesCard
        }
    }

    // MARK: - 卡片 1：key + 连通性

    private var keyCard: some View {
        VStack(alignment: .leading, spacing: MangoTheme.Spacing.space3) {
            SettingsCardHeader(title: "DeepSeek",
                               detail: "画布上那一句话用的就是它 —— 规划、检索、成稿三个请求都发到 api.deepseek.com。")

            MangoDivider()

            settingsRow(title: "API Key",
                        detail: "在 platform.deepseek.com 生成。只进系统钥匙串，不落盘、不进日志。") {
                HStack(spacing: 8) {
                    SecureField("sk-…", text: $state.keyDraft)
                        .textFieldStyle(.plain)
                        .font(MangoType.body)
                        .padding(.horizontal, MangoTheme.Spacing.space2)
                        .frame(width: 200, height: MangoTheme.Metric.controlHeight)
                        .background(RoundedRectangle(cornerRadius: MangoTheme.Radius.sm, style: .continuous)
                            .fill(MangoTheme.inputWell))
                        .overlay(RoundedRectangle(cornerRadius: MangoTheme.Radius.sm, style: .continuous)
                            .strokeBorder(MangoTheme.border, lineWidth: MangoTheme.Metric.hairline))
                        .onSubmit { state.save() }
                    // ⚠️ `.fixedSize()` 不是装饰：这一行内容宽超过卡片时，SwiftUI 先压 `Text`
                    //    —— 按钮标题会被压成 0 宽，只剩两个空白胶囊（实测）。MangoX 每个也这么写。
                    Button("保存") { state.save() }
                        .fixedSize()
                        .disabled(draftEmpty)
                    Button("清除") { state.clear() }
                        .fixedSize()
                        .disabled(!state.configured && state.keyDraft.isEmpty)
                }
            }

            MangoDivider()

            HStack(alignment: .top, spacing: 8) {
                Circle()
                    .fill(state.status.kind.color)
                    .frame(width: 6, height: 6)
                    .padding(.top, 5)
                Text(state.status.text)
                    .font(MangoType.meta)
                    .foregroundStyle(state.status.kind == .error ? MangoTheme.danger : MangoTheme.textSecondary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    // 两行高的地板：错误文案比「还没配 key」长，没有它整窗会跳高 15pt。
                    .frame(maxWidth: .infinity, minHeight: 30, alignment: .topLeading)
                Button(state.testing ? "测试中…" : "测试连接") { state.test() }
                    .fixedSize()
                    .disabled(state.testing || (draftEmpty && !state.configured))
            }
        }
        .settingsCard()
    }

    // MARK: - 卡片 2：脚注

    private var notesCard: some View {
        VStack(alignment: .leading, spacing: MangoTheme.Spacing.space3) {
            SettingsCardHeader(title: "说明", detail: nil)
            VStack(alignment: .leading, spacing: MangoTheme.Spacing.space1) {
                note("模型与思考强度在画布下方的输入条上选（P2.5 与输入条一起开放）。")
                note("查询文本与网页地址会发给 api.deepseek.com；读回的原文只存本地。")
                note("钥匙串条目 cn.mangoy.secrets 按命名空间合并，不碰 MangoX 的 com.mangox.vault。")
            }
        }
        .settingsCard()
    }

    private func note(_ text: LocalizedStringKey) -> some View {
        Text(text)
            .font(MangoType.meta)
            .foregroundStyle(MangoTheme.textSecondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

@MainActor
final class DeepSeekSettingsModel: ObservableObject {
    struct Status {
        enum Kind {
            case idle, ok, error, busy

            var color: Color {
                switch self {
                case .idle: MangoTheme.textTertiary
                case .ok: MangoTheme.success
                case .error: MangoTheme.danger
                case .busy: MangoTheme.warning
                }
            }
        }

        var text: String
        var kind: Kind
        static let idle = Status(text: "还没配 key", kind: .idle)
    }

    @Published var keyDraft = ""
    @Published var status: Status = .idle
    @Published var testing = false
    /// 只记"配过没有"，用来在**不读钥匙串**的前提下显示状态 ——
    /// 打开设置页就摸钥匙串的话，ad-hoc 签名的调试包每编一次都要多一个授权框。
    @Published private(set) var configured: Bool

    private let secrets: SecretStore = KeychainSecretStore()
    private static let configuredFlag = "agent.deepseek.configured"

    init() {
        configured = UserDefaults.standard.bool(forKey: Self.configuredFlag)
        if configured { status = Status(text: "已保存（存在钥匙串里）", kind: .ok) }
    }

    func save() {
        let trimmed = keyDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        do {
            try secrets.setSecret(trimmed, for: SecretKey.deepSeekAPIKey)
            UserDefaults.standard.set(true, forKey: Self.configuredFlag)
            configured = true
            keyDraft = ""
            status = Status(text: "已保存到钥匙串 · 点「测试连接」确认能通", kind: .ok)
        } catch {
            status = Status(text: "存不进钥匙串：\(error)", kind: .error)
        }
    }

    func clear() {
        do {
            try secrets.setSecret(nil, for: SecretKey.deepSeekAPIKey)
            UserDefaults.standard.set(false, forKey: Self.configuredFlag)
            configured = false
            keyDraft = ""
            status = .idle
        } catch {
            status = Status(text: "清不掉钥匙串里的 key：\(error)", kind: .error)
        }
    }

    func test() {
        // 输入框里有草稿就先用草稿测（能"先测再存"），否则读钥匙串里那条
        let draft = keyDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        let key: String?
        if !draft.isEmpty {
            key = draft
        } else {
            key = secrets.secret(for: SecretKey.deepSeekAPIKey)
        }
        guard let key, !key.isEmpty else {
            UserDefaults.standard.set(false, forKey: Self.configuredFlag)
            configured = false
            status = Status(text: "还没配 key。先在上面填一个「API Key」再点测试。", kind: .error)
            return
        }

        testing = true
        status = Status(text: "正在连 api.deepseek.com…", kind: .busy)
        Task {
            do {
                let models = try await DeepSeekClient(key: key).listModels()
                let wanted = DeepSeekClient.Model.allCases.map(\.rawValue)
                let hit = models.filter { wanted.contains($0) }
                status = Status(
                    text: "连通 · 可用模型 \(hit.isEmpty ? models.count : hit.count) 个（\(hit.joined(separator: " / "))）",
                    kind: .ok
                )
            } catch let error as DeepSeekError {
                status = Status(text: error.message, kind: .error)
            } catch {
                status = Status(text: "连不上：\(error.localizedDescription)", kind: .error)
            }
            testing = false
        }
    }
}
