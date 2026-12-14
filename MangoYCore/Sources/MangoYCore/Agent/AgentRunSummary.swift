import Foundation

/// 取消时右栏回给用户的一句话（P2 §5.4：「已取消 · 本次调用了 3 次检索」）。
///
/// 单独放在 Core 是因为它是**纯字符串**，能单测；放进 App 就只能靠肉眼。
public enum AgentRunSummary {

    /// 只列真的发生过的调用 —— 「0 次检索」只会让人以为哪儿坏了。
    public static func cancelled(searches: Int, fetches: Int, chats: Int) -> String {
        var parts: [String] = []
        if searches > 0 { parts.append("\(searches) 次检索") }
        if fetches > 0 { parts.append("\(fetches) 次读取") }
        // 规划/成稿/修复都算 chat，别写成"成稿请求"（取消时多半还没到成稿那一步）
        if chats > 0 { parts.append("\(chats) 次模型调用") }
        guard !parts.isEmpty else { return "已取消 · 还没发出任何请求" }
        return "已取消 · 本次调用了 " + parts.joined(separator: "、")
    }
}
