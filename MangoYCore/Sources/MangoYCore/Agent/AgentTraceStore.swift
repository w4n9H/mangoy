import Foundation

/// 一轮运行的完整轨迹：用户输入 + 思考 + 工具调用 + output。
/// 落盘后重开画布还能看到"上次让它做了什么、它想了什么、调了什么"。
public struct TraceRun: Identifiable, Hashable, Codable, Sendable {
    /// = TurnID（P3：与 `Origin.agent(session:)` 同一个 UUID）
    public let id: UUID
    public var startedAt: Date
    public var seconds: TimeInterval
    public var entries: [TraceEntry]
    /// 这一轮写画布的那条 ChangeSet；没写过就是 nil（只 ask / 第一步就失败）
    public var changeSetID: UUID?
    public var outcome: TurnOutcome
    /// `outcome == .asked` 时挂起的问题（下一轮前情要带）
    public var question: String?
    public var model: String?

    public init(id: UUID = UUID(), startedAt: Date = Date(), seconds: TimeInterval = 0,
                entries: [TraceEntry], changeSetID: UUID? = nil, outcome: TurnOutcome = .done,
                question: String? = nil, model: String? = nil) {
        self.id = id
        self.startedAt = startedAt
        self.seconds = seconds
        self.entries = entries
        self.changeSetID = changeSetID
        self.outcome = outcome
        self.question = question
        self.model = model
    }

    enum CodingKeys: String, CodingKey {
        case id, startedAt, seconds, entries, changeSetID, outcome, question, model
    }

    /// 手写解码：P2a 落盘的旧行没有 `changeSetID` / `outcome` / `question` / `model`，
    /// 缺省成 nil / `.done`（与 `Block.style` 同款纪律：老数据必须还能开）。
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        startedAt = try c.decodeIfPresent(Date.self, forKey: .startedAt) ?? Date()
        seconds = try c.decodeIfPresent(TimeInterval.self, forKey: .seconds) ?? 0
        entries = try c.decodeIfPresent([TraceEntry].self, forKey: .entries) ?? []
        changeSetID = try c.decodeIfPresent(UUID.self, forKey: .changeSetID)
        outcome = try c.decodeIfPresent(TurnOutcome.self, forKey: .outcome) ?? .done
        question = try c.decodeIfPresent(String.self, forKey: .question)
        model = try c.decodeIfPresent(String.self, forKey: .model)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(startedAt, forKey: .startedAt)
        try c.encode(seconds, forKey: .seconds)
        try c.encode(entries, forKey: .entries)
        try c.encodeIfPresent(changeSetID, forKey: .changeSetID)
        try c.encode(outcome, forKey: .outcome)
        try c.encodeIfPresent(question, forKey: .question)
        try c.encodeIfPresent(model, forKey: .model)
    }
}

/// 一轮的开头（P3 §3）：**第一次写画布之前**落一行。
/// 只有它没有收尾时，崩溃恢复才知道"这一轮开过但没跑完"。
public struct TraceStart: Hashable, Sendable {
    /// = TurnID
    public let runID: UUID
    public let startedAt: Date
    public let input: String

    public init(runID: UUID = UUID(), startedAt: Date = Date(), input: String) {
        self.runID = runID
        self.startedAt = startedAt
        self.input = input
    }
}

/// 折叠后的会话记录：已收尾的轮 + 开着没收尾的轮（interrupted 的原料）。
public struct TraceLog: Hashable, Sendable {
    /// 完整轮（含合成出来的 `interrupted` 轮），按一轮开始的时间顺序
    public var runs: [TraceRun]
    /// 有 start 行但没有有效 finish 行
    public var pendingStarts: [TraceStart]

    public init(runs: [TraceRun] = [], pendingStarts: [TraceStart] = []) {
        self.runs = runs
        self.pendingStarts = pendingStarts
    }
}

/// 画布级 Agent 历史：`<logRoot>/canvases/<canvasID>/agent-trace.jsonl`，只追加。
///
/// 一行两种信封（P3 §3）：
/// - `{"kind":"start",  "runID":…, "startedAt":…, "input":…}` —— 开轮
/// - `{"kind":"finish", <TraceRun 全部字段>}` —— 收尾
/// - 旧 P2a 的裸 `TraceRun` 行（没有 `kind`）照读，缺省 `outcome = .done`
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

    // MARK: - 写

    /// 开轮记号：在一轮第一次写画布之前追加
    public func appendStart(_ start: TraceStart, canvas: CanvasID) throws {
        lock.lock(); defer { lock.unlock() }
        let line = try JSONEncoder().encode(StartLine(kind: "start", runID: start.runID,
                                                     startedAt: start.startedAt, input: start.input))
        try appendLine(line, to: canvas)
    }

    /// 收尾记号：一轮结束（成功/超预算/ask/失败/取消/恢复合成）都写这一行
    public func append(_ run: TraceRun, canvas: CanvasID) throws {
        lock.lock(); defer { lock.unlock() }
        let line = try finishLine(run)
        try appendLine(line, to: canvas)
    }

    private func appendLine(_ line: Data, to canvas: CanvasID) throws {
        let url = fileURL(for: canvas)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        var payload = line
        payload.append(0x0A)
        if FileManager.default.fileExists(atPath: url.path) {
            // 上次崩在半个 JSON 上：先补换行封口，别让新行粘在坏行后面（与 EventLog 同一道保险）
            // forUpdating 不是 forWritingTo：后者写开只读不了，末尾探字节会 Bad file descriptor
            let handle = try FileHandle(forUpdating: url)
            defer { try? handle.close() }
            let size = try handle.seekToEnd()
            if size > 0 {
                try handle.seek(toOffset: size - 1)
                let last = try handle.read(upToCount: 1)
                if last?.first != 0x0A {
                    try handle.seekToEnd()
                    try handle.write(contentsOf: Data([0x0A]))
                }
            }
            try handle.seekToEnd()
            try handle.write(contentsOf: payload)
        } else {
            try payload.write(to: url, options: .atomic)
        }
    }

    /// `TraceRun` 的 JSON 对象 + `"kind":"finish"`。直接改 JSON 对象而不是再加一层信封：
    /// 解码端 `TraceRun` 忽略多出来的 `kind` 键，旧读法也认得。
    private func finishLine(_ run: TraceRun) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let raw = try encoder.encode(run)
        guard var object = try JSONSerialization.jsonObject(with: raw) as? [String: Any] else {
            throw TraceStoreError.encodeFailed
        }
        object["kind"] = "finish"
        return try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    }

    // MARK: - 读

    public func runs(for canvas: CanvasID) -> [TraceRun] {
        read(canvas).runs
    }

    /// 折叠整份文件：`start` + 配对的 `finish` → 一轮；只有 `start` → `interrupted` 轮 + `pendingStarts`。
    public func read(_ canvas: CanvasID) -> TraceLog {
        lock.lock(); defer { lock.unlock() }
        return load(for: canvas)
    }

    private enum Slot {
        case open(TraceStart)
        case closed(TraceRun)
    }

    /// 坏行跳过（崩溃留下的半行不该让整张画布的历史都没了）
    private func load(for canvas: CanvasID) -> TraceLog {
        guard let data = try? Data(contentsOf: fileURL(for: canvas)),
              let text = String(data: data, encoding: .utf8) else {
            return TraceLog()
        }
        let decoder = JSONDecoder()
        var slots: [Slot] = []
        var indexByRun: [UUID: Int] = [:]

        for line in text.split(whereSeparator: \.isNewline) {
            let data = Data(line.utf8)
            guard let probe = try? decoder.decode(KindProbe.self, from: data) else { continue }
            switch probe.kind {
            case "start":
                guard let start = try? decoder.decode(StartLine.self, from: data) else { continue }
                indexByRun[start.runID] = slots.count
                slots.append(.open(TraceStart(runID: start.runID, startedAt: start.startedAt, input: start.input)))
            case "finish", nil:
                guard let run = try? decoder.decode(TraceRun.self, from: data) else { continue }
                if let index = indexByRun.removeValue(forKey: run.id), case .open = slots[index] {
                    slots[index] = .closed(run)
                } else {
                    // 旧裸行 / 没有配对 start 的 finish：当独立一轮
                    slots.append(.closed(run))
                }
            default:
                continue
            }
        }

        var runs: [TraceRun] = []
        var pending: [TraceStart] = []
        for slot in slots {
            switch slot {
            case .closed(let run):
                runs.append(run)
            case .open(let start):
                pending.append(start)
                runs.append(Self.interruptedRun(from: start))
            }
        }
        return TraceLog(runs: runs, pendingStarts: pending)
    }

    /// 只有 start 的轮次在界面上先合成成一轮"异常退出"；
    /// §6.1 的恢复（AgentRecovery）会再落一条带准确结论的 finish 把它替换掉。
    static func interruptedRun(from start: TraceStart) -> TraceRun {
        TraceRun(id: start.runID, startedAt: start.startedAt, seconds: 0,
                 entries: [.input(start.input), .output("上次异常退出，这一轮没跑完", failed: true)],
                 outcome: .interrupted)
    }
}

public enum TraceStoreError: Error, Equatable {
    case encodeFailed
}

private struct KindProbe: Decodable {
    var kind: String?
}

private struct StartLine: Codable {
    var kind: String
    var runID: UUID
    var startedAt: Date
    var input: String
}
