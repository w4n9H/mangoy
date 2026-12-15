import Foundation

/// 一轮运行的完整轨迹：用户输入 + 思考 + 工具调用 + output。
/// 落盘后重开画布还能看到"上次让它做了什么、它想了什么、调了什么"。
public struct TraceRun: Identifiable, Hashable, Codable, Sendable {
    public let id: UUID
    public var startedAt: Date
    public var seconds: TimeInterval
    public var entries: [TraceEntry]

    public init(id: UUID = UUID(), startedAt: Date = Date(), seconds: TimeInterval = 0, entries: [TraceEntry]) {
        self.id = id
        self.startedAt = startedAt
        self.seconds = seconds
        self.entries = entries
    }
}

/// 画布级 Agent 历史：`<logRoot>/canvases/<canvasID>/agent-trace.jsonl`，一轮一行、只追加。
///
/// 为什么跟事件流放同一个画布目录：删画布时 `EventLog.remove(canvas)` 一起清掉，不留孤儿文件。
public final class AgentTraceStore: @unchecked Sendable {
    private let root: URL
    private let lock = NSLock()

    public init(root: URL = PersistenceConfig.standard.logRoot) {
        self.root = root
    }

    private func fileURL(for canvas: CanvasID) -> URL {
        root.appendingPathComponent("canvases", isDirectory: true)
            .appendingPathComponent(canvas.description, isDirectory: true)
            .appendingPathComponent("agent-trace.jsonl")
    }

    public func runs(for canvas: CanvasID) -> [TraceRun] {
        lock.lock(); defer { lock.unlock() }
        return load(for: canvas)
    }

    public func append(_ run: TraceRun, canvas: CanvasID) throws {
        lock.lock(); defer { lock.unlock() }
        let url = fileURL(for: canvas)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        var line = try encoder.encode(run)
        line.append(0x0A)
        if FileManager.default.fileExists(atPath: url.path) {
            let handle = try FileHandle(forWritingTo: url)
            defer { try? handle.close() }
            try handle.seekToEnd()
            try handle.write(contentsOf: line)
        } else {
            try line.write(to: url, options: .atomic)
        }
    }

    /// 坏行跳过（崩溃留下的半行不该让整张画布的历史都没了）
    private func load(for canvas: CanvasID) -> [TraceRun] {
        guard let data = try? Data(contentsOf: fileURL(for: canvas)),
              let text = String(data: data, encoding: .utf8) else { return [] }
        let decoder = JSONDecoder()
        return text.split(separator: "\n").compactMap { line in
            try? decoder.decode(TraceRun.self, from: Data(line.utf8))
        }
    }
}
