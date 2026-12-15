import Foundation

/// P5.1 §3.2 的可测模型缝：生产接 `ChatClient`，单测接按脚本回话的假实现。
/// 拒答用例靠它断言「没调模型 / 只调了裁判 / 调了几次」。
public protocol TextCompleter: Sendable {
    func complete(_ messages: [ChatMessage], options: ChatClient.Options) async throws -> ChatReply
}

extension ChatClient: @unchecked Sendable {}
extension ChatClient: TextCompleter {}
