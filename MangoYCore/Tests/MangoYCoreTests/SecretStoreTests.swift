import XCTest
@testable import MangoYCore

/// P2.1 的凭据层：逻辑键存取 + **服务名必须和 MangoX 分开** + 真钥匙串往返（默认跳过）。
final class SecretStoreTests: XCTestCase {

    func testMemoryStoreRoundTripAndClear() throws {
        let store = MemorySecretStore()
        XCTAssertNil(store.secret(for: SecretKey.deepSeekAPIKey))

        try store.setSecret("sk-abc", for: SecretKey.deepSeekAPIKey)
        XCTAssertEqual(store.secret(for: SecretKey.deepSeekAPIKey), "sk-abc")

        try store.setSecret("  ", for: SecretKey.deepSeekAPIKey)   // 空白 = 清除
        XCTAssertNil(store.secret(for: SecretKey.deepSeekAPIKey))
    }

    func testKeychainEntryDoesNotCollideWithMangoX() {
        // 两个 App 撞同一个 service/account 会静默共用一个条目（互相覆盖，谁都不报错）
        XCTAssertNotEqual(KeychainSecretStore.service, "com.mangox.vault")
        XCTAssertEqual(KeychainSecretStore.service, "cn.mangoy.secrets")
        // 逻辑键带命名空间：将来加凭据不改条目数
        XCTAssertTrue(SecretKey.deepSeekAPIKey.hasPrefix("agent."))
    }

    /// 真钥匙串往返。**默认跳过**：`swift test` 的进程是 ad-hoc 签名的 xctest，
    /// 碰登录钥匙串可能弹授权框，门禁不该卡在一个人工确认上（MangoX 在冒烟里建出过真条目）。
    /// 需要验时：`MANGOY_KEYCHAIN_TESTS=1 swift test --filter SecretStoreTests`。
    func testKeychainRoundTripWhenExplicitlyEnabled() throws {
        guard ProcessInfo.processInfo.environment["MANGOY_KEYCHAIN_TESTS"] == "1" else {
            throw XCTSkip("未设 MANGOY_KEYCHAIN_TESTS=1，跳过真钥匙串")
        }
        let store = KeychainSecretStore()
        try store.setSecret(nil, for: SecretKey.deepSeekAPIKey)

        try store.setSecret("sk-roundtrip-\(UUID().uuidString)", for: SecretKey.deepSeekAPIKey)
        // 新实例 = 进程内的 cache 没了，必须从钥匙串读回来（否则"写成功了、重启就丢"照样绿）
        let value = KeychainSecretStore().secret(for: SecretKey.deepSeekAPIKey)
        XCTAssertNotNil(value)
        XCTAssertTrue(value?.hasPrefix("sk-roundtrip-") ?? false)

        try store.setSecret(nil, for: SecretKey.deepSeekAPIKey)
        XCTAssertNil(KeychainSecretStore().secret(for: SecretKey.deepSeekAPIKey))
    }
}
