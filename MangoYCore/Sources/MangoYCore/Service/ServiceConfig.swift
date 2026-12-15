import Foundation

/// P5.2 §4.1：外部调用可以读取哪些画布。
/// - `.allActive`：全部非归档画布（默认）
/// - `.tags(ids)`：仅指定标签；空列表 = 什么都不允许（绝不退化成"全部"）
public enum ServiceReadScope: Codable, Hashable, Sendable {
    case allActive
    case tags([TagID])
}

public enum ServiceConfigError: Error, Equatable, LocalizedError {
    case invalidPort(Int)

    public var errorDescription: String? {
        switch self {
        case .invalidPort(let port):
            return "端口需在 1024–65535 之间（当前 \(port)）"
        }
    }
}

/// P5.2 §4.1：开放服务的持久化配置（端口 / 允许读取）。
/// **不含服务开关与写开关**：开关不持久化（D7 默认关），写能力不进 P5.2（§9 #6）。
public struct ServiceConfig: Codable, Hashable, Sendable {
    public var port: UInt16
    public var readScope: ServiceReadScope

    public static let defaultPort: UInt16 = 8787
    public static let portRange = 1024...65535

    public static let `default` = ServiceConfig()

    public init(port: UInt16 = ServiceConfig.defaultPort, readScope: ServiceReadScope = .allActive) {
        self.port = port
        self.readScope = readScope
    }

    /// 端口范围校验（1024–65535）；越界拒绝保存。
    public static func isValidPort(_ port: Int) -> Bool {
        portRange.contains(port)
    }

    public static func validatedPort(_ input: Int) throws -> UInt16 {
        guard isValidPort(input) else { throw ServiceConfigError.invalidPort(input) }
        return UInt16(input)
    }

    /// 清理已不存在的标签 id；返回清理后的配置与清掉的数量。
    public func pruned(validTagIDs: Set<TagID>) -> (config: ServiceConfig, removed: Int) {
        guard case .tags(let ids) = readScope else { return (self, 0) }
        let kept = ids.filter { validTagIDs.contains($0) }
        let removed = ids.count - kept.count
        guard removed > 0 else { return (self, 0) }
        var out = self
        out.readScope = .tags(kept)
        return (out, removed)
    }

    /// 老配置文件缺字段 / 越界端口 → 回默认，不让一个坏字段把设置全部打回默认。
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let rawPort = try c.decodeIfPresent(Int.self, forKey: .port) ?? Int(Self.defaultPort)
        if Self.isValidPort(rawPort), let port = UInt16(exactly: rawPort) {
            self.port = port
        } else {
            self.port = Self.defaultPort
        }
        self.readScope = try c.decodeIfPresent(ServiceReadScope.self, forKey: .readScope) ?? .allActive
    }
}

public struct ServiceConfigStore: Sendable {
    /// `~/.mangoy/service/config.json`；与事件流/投影同一根目录，`MANGOY_HOME` 可整体改道。
    public static var defaultURL: URL {
        let root: URL
        if let override = ProcessInfo.processInfo.environment["MANGOY_HOME"], !override.isEmpty {
            root = URL(fileURLWithPath: (override as NSString).expandingTildeInPath, isDirectory: true)
        } else {
            root = EventLog.defaultRoot
        }
        return root.appendingPathComponent("service/config.json")
    }

    public let url: URL

    public init(url: URL = ServiceConfigStore.defaultURL) {
        self.url = url
    }

    /// 文件缺失 / 坏 JSON / 读失败 → 默认值（不抛、不崩）。
    public func load() -> ServiceConfig {
        guard let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode(ServiceConfig.self, from: data) else {
            return .default
        }
        return decoded
    }

    /// 原子写；端口越界抛 `invalidPort`，写盘失败也抛（UI 显示红字）。
    public func save(_ config: ServiceConfig) throws {
        guard ServiceConfig.isValidPort(Int(config.port)) else {
            throw ServiceConfigError.invalidPort(Int(config.port))
        }
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(config)
        try data.write(to: url, options: .atomic)
    }
}
