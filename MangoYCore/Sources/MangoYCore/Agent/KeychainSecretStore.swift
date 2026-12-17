import Foundation
import Security

/// 钥匙串：**一个条目**装下全部凭据，值是 JSON 字典（逻辑键 → 明文）。
///
/// 为什么一个条目而不是"一条凭据一个条目"：macOS 的授权粒度是**每个条目一次**，
/// 两条凭据就是每次启动两个授权框。MangoX 的 `SecretVault` 为此把三处 service 并成了一条。
///
/// ⚠️ service 必须与 MangoX（`com.mangox.vault`）不同 —— 两个 App 撞同一个 service/account
/// 会互相覆盖同一个凭据条目，而且**谁都不会报错**。
public final class KeychainSecretStore: SecretStore {
    /// Debug 包（`moofs.mangoy.dev`）走 `cn.mangoy.dev.secrets`：开发/走查里输 key 不会覆盖正式包的凭据。
    public static var service: String {
        #if DEBUG
        if Bundle.main.bundleIdentifier == "moofs.mangoy.dev" { return "cn.mangoy.dev.secrets" }
        #endif
        return "cn.mangoy.secrets"
    }
    public static let account = "v1"

    private var cache: [String: String]?
    /// 条目在不在（决定写的时候 update 还是 add）
    private var exists = false
    private let lock = NSRecursiveLock()

    public init() {}

    public func secret(for key: String) -> String? {
        #if DEBUG
        // P6.2：性能走查跑（MANGOY_PERF_LOG）不碰真实钥匙串——每次重建调试包的签名变化
        // 都会弹一次授权框，把启动和帧率测量全卡住；也让走查不读取用户真实 key。
        if ProcessInfo.processInfo.environment["MANGOY_PERF_LOG"] != nil { return nil }
        #endif
        lock.lock(); defer { lock.unlock() }
        loadIfNeeded()
        return cache?[key]
    }

    public func setSecret(_ value: String?, for key: String) throws {
        lock.lock(); defer { lock.unlock() }
        loadIfNeeded()
        var next = cache ?? [:]
        // 空白串 = 清除；同时剪掉粘贴带入的换行/空格（否则请求头里带 "\n" 直接 400）
        let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if trimmed.isEmpty { next.removeValue(forKey: key) } else { next[key] = trimmed }
        try persist(next)
        cache = next
    }

    // MARK: - 内部

    private static func baseQuery() -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account]
    }

    /// 首次访问才碰钥匙串（P2 §7：进程启动不读，用户真要用时才读一次）。
    private func loadIfNeeded() {
        guard cache == nil else { return }
        var query = Self.baseQuery()
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &out)
        guard status == errSecSuccess, let data = out as? Data else {
            cache = [:]; exists = false
            return
        }
        cache = (try? JSONDecoder().decode([String: String].self, from: data)) ?? [:]
        exists = true
    }

    /// 整条重写：空 → 删条目；非空 → 先 update，条目没了再 add。
    private func persist(_ dict: [String: String]) throws {
        if dict.isEmpty {
            guard exists else { return }
            let status = SecItemDelete(Self.baseQuery() as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound else {
                throw KeychainError(status: status)
            }
            exists = false
            return
        }
        let data = try JSONEncoder().encode(dict)
        let status = SecItemUpdate(Self.baseQuery() as CFDictionary,
                                   [kSecValueData as String: data] as CFDictionary)
        if status == errSecSuccess { exists = true; return }
        guard status == errSecItemNotFound else { throw KeychainError(status: status) }
        var add = Self.baseQuery()
        add[kSecValueData as String] = data
        // 首次解锁后可读：Agent 生成不需要用户此刻正守在屏幕前
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        let added = SecItemAdd(add as CFDictionary, nil)
        guard added == errSecSuccess else { throw KeychainError(status: added) }
        exists = true
    }
}

public struct KeychainError: Error, CustomStringConvertible {
    public let status: OSStatus
    public var description: String {
        let detail = SecCopyErrorMessageString(status, nil) as String? ?? "OSStatus \(status)"
        return "钥匙串操作失败：\(detail)"
    }
}
