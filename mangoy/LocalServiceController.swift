import AppKit
import Combine
import Foundation
import MangoYCore

/// P5.2 §4.2：服务运行状态（只在设置页展示，不做菜单栏常驻）。
enum ServiceState: Equatable {
    case off
    case starting
    case running(port: UInt16)
    case failed(message: String)

    var isOn: Bool {
        switch self {
        case .starting, .running: return true
        case .off, .failed: return false
        }
    }

    var isRunning: Bool {
        if case .running = self { return true }
        return false
    }
}

/// 锁保护的小盒子：让非主线程的 `ragConfig` / `completerProvider` 闭包能读到主线程状态。
private final class ConfigSnapshotBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value: RAGConfig

    init(_ value: RAGConfig) {
        self.value = value
    }

    func get() -> RAGConfig {
        lock.lock()
        defer { lock.unlock() }
        return value
    }

    func set(_ newValue: RAGConfig) {
        lock.lock()
        value = newValue
        lock.unlock()
    }
}

private final class SecretBox: @unchecked Sendable {
    private let secrets: SecretStore

    init(_ secrets: SecretStore) {
        self.secrets = secrets
    }

    func completer() throws -> TextCompleter {
        guard let key = secrets.secret(for: SecretKey.deepSeekAPIKey), !key.isEmpty else {
            throw RAGError.modelUnavailable("还没配置模型密钥：先到 设置 → 模型 填 DeepSeek API Key（⌘,）")
        }
        // 开放服务路径单独收窄重试：单次 ≤15s × 2 次 + 1s 退避 = 31s/模型调用；
        // 一次 /v1/ask 最多 3 次调用（门控 1 + 回答至多 2）≤ 93s，落在 LoopbackServer 120s 推理预算内
        return ChatClient(key: key, policy: RetryPolicy(maxAttempts: 2, backoff: [1], attemptTimeout: 15))
    }
}

/// P5.2b：开放服务的 App 侧生命周期管理器。
/// 持 `LoopbackServer`（仅 127.0.0.1）、发布状态、生成并只把 token 留在内存、绑定配置、退出时停。
/// 服务开关不持久化：启动一律关闭，每次开启生成新 token。
@MainActor
final class LocalServiceController: ObservableObject {
    @Published private(set) var state: ServiceState = .off
    @Published private(set) var config: ServiceConfig
    @Published private(set) var token: ServiceToken?
    @Published private(set) var calls: [ServiceCall] = []
    @Published private(set) var configError: String?
    @Published private(set) var tagCleanupNotice: String?

    private let store: CanvasStore
    private let ragSettings: RAGSettingsModel
    private let secretBox: SecretBox
    private let configStore: ServiceConfigStore
    private let log: CallLogStore
    private let ragSnapshot: ConfigSnapshotBox
    private var cancellables = Set<AnyCancellable>()
    private var server: LoopbackServer?
    private var service: LocalService?
    private var terminateObserver: NSObjectProtocol?

    init(
        store: CanvasStore,
        ragSettings: RAGSettingsModel,
        secrets: SecretStore? = nil,
        configStore: ServiceConfigStore = ServiceConfigStore(),
        log: CallLogStore = CallLogStore()
    ) {
        self.store = store
        self.ragSettings = ragSettings
        self.secretBox = SecretBox(secrets ?? AgentSession.secretsForLaunch())
        self.configStore = configStore
        self.log = log
        self.ragSnapshot = ConfigSnapshotBox(ragSettings.config)
        self.config = configStore.load()

        ragSettings.$config
            .sink { [weak self] newValue in
                self?.ragSnapshot.set(newValue)
            }
            .store(in: &cancellables)

        // 配置里被删掉的标签 id：启动时清理并提示重选
        pruneMissingTags()

        // 退出时停服务；监听随进程释放，无守护进程
        terminateObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.turnOff()
            }
        }
    }

    deinit {
        if let terminateObserver {
            NotificationCenter.default.removeObserver(terminateObserver)
        }
    }

    // MARK: - 派生状态

    var isOn: Bool { state.isOn }

    var readScopeIsEmpty: Bool {
        if case .tags(let ids) = config.readScope { return ids.isEmpty }
        return false
    }

    /// 标签清空时禁用开启（绝不退化成"全部"）
    var canTurnOn: Bool { !readScopeIsEmpty }

    var statusText: String {
        switch state {
        case .off: return "已关闭 · 其他应用无法访问"
        case .starting: return "正在启动…"
        case .running(let port): return "运行中 · 监听 127.0.0.1:\(port)"
        case .failed: return "未运行 · 启动失败"
        }
    }

    var appVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.0.0"
    }

    // MARK: - 开关与口令

    func turnOn() {
        guard !state.isOn, !readScopeIsEmpty else { return }
        configError = nil
        state = .starting

        let issued = makeToken()
        token = issued
        let currentConfig = config
        let localService = LocalService(
            store: store,
            log: log,
            token: issued,
            config: currentConfig,
            version: appVersion,
            ragConfig: { [ragSnapshot] in ragSnapshot.get() },
            completerProvider: { [secretBox] in try secretBox.completer() },
            now: { Date() }
        )
        service = localService

        let listener = LoopbackServer(port: currentConfig.port) { [weak self] request in
            let response = await localService.handle(request)
            await self?.refreshCalls()
            return response
        }
        server = listener
        listener.start { [weak self, weak listener] newState in
            Task { @MainActor in
                guard let self, let listener, self.server === listener else { return }
                switch newState {
                case .starting:
                    break
                case .listening(let port):
                    self.state = .running(port: port)
                case .failed(let message):
                    self.server = nil
                    self.service = nil
                    self.token = nil
                    self.state = .failed(message: message)
                    listener.stop()
                case .stopped:
                    if self.state.isOn {
                        self.state = .off
                        self.token = nil
                        self.service = nil
                    }
                }
            }
        }
    }

    func turnOff() {
        let active = server
        server = nil
        service = nil
        token = nil
        state = .off
        active?.stop()
    }

    func regenerateToken() {
        guard state.isOn, let service else { return }
        let next = makeToken()
        token = next
        service.update(token: next)
    }

    /// 重新生成后旧口令立即失效；进行中的请求已带旧口令收尾，之后 401。
    private func makeToken() -> ServiceToken {
        #if DEBUG
        // 走查口子：`MANGOY_SERVICE_TOKEN` 固定本次口令，方便 curl 手测（仅 DEBUG）
        if let forced = ProcessInfo.processInfo.environment["MANGOY_SERVICE_TOKEN"], !forced.isEmpty {
            return ServiceToken(value: forced, issuedAt: Date())
        }
        #endif
        return ServiceToken.generate()
    }

    // MARK: - 配置修改

    @discardableResult
    func setPort(_ input: Int) -> Bool {
        let port: UInt16
        do {
            port = try ServiceConfig.validatedPort(input)
        } catch {
            configError = (error as? LocalizedError)?.errorDescription ?? "端口需在 1024–65535 之间"
            return false
        }
        var next = config
        next.port = port
        guard persist(next) else { return false }
        if case .failed = state { state = .off }
        return true
    }

    func setReadScope(_ scope: ServiceReadScope) {
        var next = config
        next.readScope = scope
        guard next != config else { return }
        persist(next)
    }

    func reportConfigError(_ message: String) {
        configError = message
    }

    @discardableResult
    private func persist(_ next: ServiceConfig) -> Bool {
        do {
            try configStore.save(next)
            config = next
            configError = nil
            service?.update(config: next)
            return true
        } catch {
            configError = (error as? LocalizedError)?.errorDescription ?? "设置没写进磁盘：\(error.localizedDescription)"
            return false
        }
    }

    /// 清理配置里已不存在的标签 id；提示重选，清空则开关禁用（不退化成"全部"）。
    func pruneMissingTags() {
        let valid = Set(store.state.tags.keys)
        let result = config.pruned(validTagIDs: valid)
        guard result.removed > 0 else { return }
        config = result.config
        tagCleanupNotice = "部分标签已不存在，请重新选择"
        if readScopeIsEmpty, state.isOn { turnOff() }
        do {
            try configStore.save(config)
        } catch {
            configError = (error as? LocalizedError)?.errorDescription ?? "设置没写进磁盘"
        }
    }

    // MARK: - 调用记录

    func refreshCalls() async {
        #if DEBUG
        let start = CFAbsoluteTimeGetCurrent()
        #endif
        let latest = await log.recent(limit: 50)
        calls = latest
        #if DEBUG
        let ms = (CFAbsoluteTimeGetCurrent() - start) * 1000
        PerfProbe.mark("service-calls-refresh", String(format: "ms=%.2f count=%d", ms, latest.count))
        #endif
    }

    func clearCalls() async {
        await log.clear()
        calls = []
    }
}
