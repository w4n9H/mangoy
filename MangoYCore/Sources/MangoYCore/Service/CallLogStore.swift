import Foundation

/// P5.2 §4.4：调用记录存储（`~/.mangoy/service/calls.jsonl`，append-only JSONL）。
/// 不进画布事件流、不参与 D1 重放、不是投影；读时坏行跳过并计数；文件 > 1 MB 保留最近 500 条重写。
public actor CallLogStore {
    public static let maxFileBytes = 1_048_576
    public static let trimKeepCount = 500
    public static let recentDefaultLimit = 50

    public static var defaultURL: URL {
        let root: URL
        if let override = ProcessInfo.processInfo.environment["MANGOY_HOME"], !override.isEmpty {
            root = URL(fileURLWithPath: (override as NSString).expandingTildeInPath, isDirectory: true)
        } else {
            root = EventLog.defaultRoot
        }
        return root.appendingPathComponent("service/calls.jsonl")
    }

    public let url: URL
    /// 最近一次读取时跳过的坏行数（不崩；只做诊断展示）。
    public private(set) var lastSkippedLineCount = 0

    public init(url: URL = CallLogStore.defaultURL) {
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

    /// 追加一条；失败只记日志不抛（不打断响应）。
    public func append(_ call: ServiceCall) {
        do {
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            var data = try Self.makeEncoder().encode(call)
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
            #if DEBUG
            // 只在调试构建打日志：正式构建不往 stderr 写文件路径/系统错误
            print("[CallLogStore] 写入调用记录失败：\(error)")
            #endif
        }
    }

    /// 按时间倒序返回最近 `limit` 条。
    public func recent(limit: Int = recentDefaultLimit) -> [ServiceCall] {
        guard limit > 0 else { return [] }
        let calls = decodeAll()
        return Array(calls.suffix(limit).reversed())
    }

    /// 全部可解析记录（时间正序）。
    public func all() -> [ServiceCall] {
        decodeAll()
    }

    /// 清空记录（设置页「清空记录」）。
    public func clear() {
        lastSkippedLineCount = 0
        try? FileManager.default.removeItem(at: url)
    }

    // MARK: - 内部

    private func decodeAll() -> [ServiceCall] {
        guard let data = try? Data(contentsOf: url), !data.isEmpty else {
            lastSkippedLineCount = 0
            return []
        }
        let decoder = Self.makeDecoder()
        var calls: [ServiceCall] = []
        var skipped = 0
        for line in data.split(separator: 0x0A, omittingEmptySubsequences: true) {
            let trimmed = line.trimmingASCIIWhitespace()
            guard !trimmed.isEmpty else { continue }
            if let call = try? decoder.decode(ServiceCall.self, from: Data(trimmed)) {
                calls.append(call)
            } else {
                skipped += 1
            }
        }
        lastSkippedLineCount = skipped
        return calls
    }

    private func trimIfNeeded() throws {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        let size = (attributes[.size] as? NSNumber)?.intValue ?? 0
        guard size > Self.maxFileBytes else { return }
        let kept = Array(decodeAll().suffix(Self.trimKeepCount))
        let encoder = Self.makeEncoder()
        var payload = Data()
        for call in kept {
            var line = try encoder.encode(call)
            line.append(0x0A)
            payload.append(line)
        }
        try payload.write(to: url, options: .atomic)
    }
}

private extension Data.SubSequence {
    /// 只裁掉行尾 \r 等空白（不改变 JSON 内容）。
    func trimmingASCIIWhitespace() -> Data.SubSequence {
        var slice = self
        while let last = slice.last, last == 0x0D || last == 0x20 || last == 0x09 {
            slice = slice.dropLast()
        }
        return slice
    }
}
