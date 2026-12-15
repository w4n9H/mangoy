import Foundation
import MangoYCore

/// P5.1b：应用内提问的组装层。
/// 只做三件事：取钥匙串 key → 造 `ChatClient` → 调 `RAGAnswerEngine`；配置快照由调用方传入。
@MainActor
final class RAGCoordinator {
    private let secrets: SecretStore

    /// 默认参数在非隔离上下文求值，不能直接写 `AgentSession.secretsForLaunch()`（@MainActor）——
    /// 与 `CanvasStore.init` 同一个坑，改为 nil 后在 init 体内解析。
    init(secrets: SecretStore? = nil) {
        self.secrets = secrets ?? AgentSession.secretsForLaunch()
    }

    func ask(
        question: String,
        scope: AskScope,
        config: RAGConfig,
        in store: CanvasStore,
        onPhase: @escaping @MainActor (RAGPhase) -> Void
    ) async throws -> RAGAnswer {
        guard let key = secrets.secret(for: SecretKey.deepSeekAPIKey), !key.isEmpty else {
            throw RAGError.modelUnavailable("还没配置模型密钥：先到 设置 → 模型 填 DeepSeek API Key（⌘,）")
        }
        let completer = ChatClient(key: key)
        let engine = RAGAnswerEngine(config: config)
        return try await engine.answer(
            question: question,
            scope: scope,
            in: store,
            completer: completer,
            onPhase: onPhase
        )
    }
}
