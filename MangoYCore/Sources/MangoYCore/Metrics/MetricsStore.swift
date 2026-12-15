import Foundation

/// P6.3 §5.3：本地指标存储（`~/.mangoy/metrics/events.jsonl`，append-only JSONL）。
/// 不进画布事件流、不参与 D1 重放、不联网。写入失败静默（不打断主流程）；
/// 读时坏行跳过并计数；文件 > 1 MB 保留最近 2000 条重写。
public actor MetricsStore {
    public static let maxFileBytes = 1_048_576
    public static let trimKeepCount = 2000

    public static var defaultURL: URL {
        let root: URL
        if let override = ProcessInfo.processInfo.environment["MANGOY_HOME"], !override.isEmpty {
            root = URL(fileURLWithPath: (override as NSString).expandingTildeInPath, isDirectory: true)
        } else {
            root = EventLog.defaultRoot
        }
        return root.appendingPathComponent("metrics/events.jsonl")
    }

    public let url: URL
    /// 最近一次读取时跳过的坏行数（不崩；只做诊断）。
    public private(set) var lastSkippedLineCount = 0

    public init(url: URL = MetricsStore.defaultURL) {
        self.url = url
    }

    private static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }

    private static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }

    /// 追加一条；失败静默（指标不能打断主流程）。
    public func record(_ event: MetricEvent) {
        do {
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            var data = try Self.makeEncoder().encode(event)
            data.append(0x0A)
            if FileManager.default.fileExists(atPath: url.path) {
                let handle = try FileHandle(forWritingTo: url)
                defer { try? handle.close() }
                try handle.seekToEnd()
                try handle.write(contentsOf: data)
            } else {
                try data.write(to: url, options: .atomic)
            }
            try trimIfNeeded()
        } catch {
            // 静默：不写 stderr、不弹窗、不阻断
        }
    }

    /// 全部可解析记录（时间正序）。
    public func all() -> [MetricEvent] {
        decodeAll()
    }

    /// 清空统计（设置页「清空统计」）。
    public func clear() {
        lastSkippedLineCount = 0
        try? FileManager.default.removeItem(at: url)
    }

    private func decodeAll() -> [MetricEvent] {
        guard let data = try? Data(contentsOf: url),
              let text = String(data: data, encoding: .utf8) else {
            lastSkippedLineCount = 0
            return []
        }
        let decoder = Self.makeDecoder()
        var events: [MetricEvent] = []
        var skipped = 0
        for line in text.split(separator: "\n", omittingEmptySubsequences: true) {
            guard let lineData = String(line).data(using: .utf8) else {
                skipped += 1
                continue
            }
            if let event = try? decoder.decode(MetricEvent.self, from: lineData) {
                events.append(event)
            } else {
                skipped += 1
            }
        }
        lastSkippedLineCount = skipped
        return events.sorted { $0.at < $1.at }
    }

    private func trimIfNeeded() throws {
        let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
        let size = (attrs[.size] as? NSNumber)?.intValue ?? 0
        guard size > Self.maxFileBytes else { return }
        let all = decodeAll()
        // 条数不超过保留量时裁不动（重写也是同一份），直接跳过，避免每条都重写大文件
        guard all.count > Self.trimKeepCount else { return }
        let kept = Array(all.suffix(Self.trimKeepCount))
        var out = Data()
        let encoder = Self.makeEncoder()
        for event in kept {
            out.append(try encoder.encode(event))
            out.append(0x0A)
        }
        try out.write(to: url, options: .atomic)
    }
}
