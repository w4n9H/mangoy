import Foundation

/// 凭据存取的最小面。**只有一个实现碰钥匙串**，其余全走内存替身 ——
/// 单测不该为了验一条错误文案去动用户的登录钥匙串（MangoX 踩过：冒烟在真钥匙串里建条目）。
public protocol SecretStore: AnyObject {
    func secret(for key: String) -> String?
    /// 传 nil 或空串 = 删掉。
    func setSecret(_ value: String?, for key: String) throws
}

/// 逻辑键。带命名空间，将来加凭据不改条目数（MangoX `SecretVault` 同一条约定）。
public enum SecretKey {
    public static let deepSeekAPIKey = "agent.deepseek"
}

public final class MemorySecretStore: SecretStore {
    private var values: [String: String]

    public init(_ values: [String: String] = [:]) { self.values = values }

    public func secret(for key: String) -> String? { values[key] }

    public func setSecret(_ value: String?, for key: String) throws {
        // 空白串 = 清除，且顺手把粘贴带进来的换行/空格剪掉（从网页复制 key 最常见的坏输入）
        let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if trimmed.isEmpty { values.removeValue(forKey: key) } else { values[key] = trimmed }
    }
}
