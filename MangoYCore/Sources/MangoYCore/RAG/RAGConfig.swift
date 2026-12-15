import Foundation

extension ThinkingLevel: Codable {}

/// P5.1 §3.4：RAG 旋钮（设置 → 库内问答），存 `~/.mangoy/rag/config.json`。
/// 每次提问 / `/v1/ask` 开始时取快照，修改只影响下一次请求。
public struct RAGConfig: Codable, Hashable, Sendable {
    // 模型（默认 flash + thinking 关）
    public var answerModel: String
    public var answerThinking: ThinkingLevel
    public var gateModel: String

    // 检索（§3.1）
    public var recallLimit: Int
    public var perCanvasLimit: Int
    /// 预留字段：原 P5.1c（内置语义召回）已冻结，UI 不暴露、引擎不消费；保留只为配置兼容。
    public var semanticRecallEnabled: Bool

    // 相关性筛选（§3.2）
    public var gateEnabled: Bool
    public var gateThreshold: Int

    // 证据预算（§3.3）
    public var evidenceMaxSegments: Int
    public var evidenceMaxChars: Int

    public static let recallLimitRange = 8...50
    public static let perCanvasLimitRange = 1...10
    public static let gateThresholdRange = 0...10
    public static let evidenceMaxSegmentsRange = 1...24
    public static let evidenceMaxCharsRange = 1000...20000

    public static let `default` = RAGConfig()

    public init(
        answerModel: String = DeepSeekClient.Model.flash.rawValue,
        answerThinking: ThinkingLevel = .off,
        gateModel: String = DeepSeekClient.Model.flash.rawValue,
        recallLimit: Int = 24,
        perCanvasLimit: Int = 4,
        semanticRecallEnabled: Bool = false,
        gateEnabled: Bool = true,
        gateThreshold: Int = 6,
        evidenceMaxSegments: Int = 12,
        evidenceMaxChars: Int = 6000
    ) {
        self.answerModel = answerModel
        self.answerThinking = answerThinking
        self.gateModel = gateModel
        self.recallLimit = recallLimit
        self.perCanvasLimit = perCanvasLimit
        self.semanticRecallEnabled = semanticRecallEnabled
        self.gateEnabled = gateEnabled
        self.gateThreshold = gateThreshold
        self.evidenceMaxSegments = evidenceMaxSegments
        self.evidenceMaxChars = evidenceMaxChars
    }

    /// 缺失字段（老配置文件）回默认，不让一个缺字段把用户全部设置打回默认。
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = RAGConfig.default
        answerModel = try c.decodeIfPresent(String.self, forKey: .answerModel) ?? d.answerModel
        answerThinking = try c.decodeIfPresent(ThinkingLevel.self, forKey: .answerThinking) ?? d.answerThinking
        gateModel = try c.decodeIfPresent(String.self, forKey: .gateModel) ?? d.gateModel
        recallLimit = try c.decodeIfPresent(Int.self, forKey: .recallLimit) ?? d.recallLimit
        perCanvasLimit = try c.decodeIfPresent(Int.self, forKey: .perCanvasLimit) ?? d.perCanvasLimit
        semanticRecallEnabled = try c.decodeIfPresent(Bool.self, forKey: .semanticRecallEnabled) ?? d.semanticRecallEnabled
        gateEnabled = try c.decodeIfPresent(Bool.self, forKey: .gateEnabled) ?? d.gateEnabled
        gateThreshold = try c.decodeIfPresent(Int.self, forKey: .gateThreshold) ?? d.gateThreshold
        evidenceMaxSegments = try c.decodeIfPresent(Int.self, forKey: .evidenceMaxSegments) ?? d.evidenceMaxSegments
        evidenceMaxChars = try c.decodeIfPresent(Int.self, forKey: .evidenceMaxChars) ?? d.evidenceMaxChars
    }

    /// 越界夹回、未知模型名回 flash；load/save 都过一遍。
    public func clamped() -> RAGConfig {
        var out = self
        let knownModels = Set(DeepSeekClient.Model.allCases.map(\.rawValue))
        if !knownModels.contains(out.answerModel) { out.answerModel = DeepSeekClient.Model.flash.rawValue }
        if !knownModels.contains(out.gateModel) { out.gateModel = DeepSeekClient.Model.flash.rawValue }
        out.recallLimit = min(max(out.recallLimit, Self.recallLimitRange.lowerBound), Self.recallLimitRange.upperBound)
        out.perCanvasLimit = min(max(out.perCanvasLimit, Self.perCanvasLimitRange.lowerBound), Self.perCanvasLimitRange.upperBound)
        out.gateThreshold = min(max(out.gateThreshold, Self.gateThresholdRange.lowerBound), Self.gateThresholdRange.upperBound)
        out.evidenceMaxChars = min(max(out.evidenceMaxChars, Self.evidenceMaxCharsRange.lowerBound), Self.evidenceMaxCharsRange.upperBound)
        let seg = min(max(out.evidenceMaxSegments, Self.evidenceMaxSegmentsRange.lowerBound), Self.evidenceMaxSegmentsRange.upperBound)
        out.evidenceMaxSegments = min(seg, out.recallLimit)
        return out
    }
}

public struct RAGConfigStore: Sendable {
    /// `~/.mangoy/rag/config.json`；与事件流/投影同一根目录，`MANGOY_HOME` 可整体改道。
    public static var defaultURL: URL {
        let root: URL
        if let override = ProcessInfo.processInfo.environment["MANGOY_HOME"], !override.isEmpty {
            root = URL(fileURLWithPath: (override as NSString).expandingTildeInPath, isDirectory: true)
        } else {
            root = EventLog.defaultRoot
        }
        return root.appendingPathComponent("rag/config.json")
    }

    public let url: URL

    public init(url: URL = RAGConfigStore.defaultURL) {
        self.url = url
    }

    /// 文件缺失 / 坏 JSON / 读失败 → 默认值（不抛、不崩）；读到越界值夹回。
    public func load() -> RAGConfig {
        guard let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode(RAGConfig.self, from: data) else {
            return RAGConfig.default
        }
        return decoded.clamped()
    }

    /// 原子写；失败抛错不吞（UI 保留内存值并显示黄字）。
    public func save(_ config: RAGConfig) throws {
        let clamped = config.clamped()
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(clamped)
        try data.write(to: url, options: .atomic)
    }
}
