import Foundation

/// 落盘位置：事件流根目录 + 投影数据库。测试要能指到临时目录，所以是注入的，不写死。
public struct PersistenceConfig: Sendable {
    public var logRoot: URL
    public var databaseURL: URL

    public init(logRoot: URL, databaseURL: URL) {
        self.logRoot = logRoot
        self.databaseURL = databaseURL
    }

    /// `~/.mangoy/canvases/...` + `~/.mangoy/mangoy.db`
    /// 可用 `MANGOY_HOME` 覆盖（验证/多套数据时不必动用户的真实目录）。
    public static var standard: PersistenceConfig {
        let root: URL
        if let override = ProcessInfo.processInfo.environment["MANGOY_HOME"], !override.isEmpty {
            root = URL(fileURLWithPath: (override as NSString).expandingTildeInPath, isDirectory: true)
        } else {
            root = EventLog.defaultRoot
        }
        return PersistenceConfig(
            logRoot: root,
            databaseURL: root.appendingPathComponent("mangoy.db")
        )
    }
}

/// 启动时对每条画布做的判断结果。**不是日志，是要给用户看的**——
/// 尤其是"从索引恢复"这种，必须说出来（P1 §6 第 4 条：绝不静默丢数据）。
public enum BootstrapIssue: Sendable, Equatable {
    /// JSONL 没了/空了，靠投影反推出事件流
    case recoveredFromProjection(CanvasID)
    /// 投影落后，用事件流补了差额
    case replayedDelta(CanvasID, from: Int, to: Int)
    /// 投影里没这张画布，全量重放
    case replayedAll(CanvasID)
    /// 事件流里有解析不了的行（崩溃留下的半行）
    case skippedCorruptLines(CanvasID, count: Int)
}

extension BootstrapIssue: CustomStringConvertible {
    public var description: String {
        switch self {
        case .recoveredFromProjection(let id):
            return "画布 \(id) 的事件流缺失，已从索引恢复"
        case .replayedDelta(let id, let from, let to):
            return "画布 \(id) 的索引落后（\(from) → \(to)），已用事件流补齐"
        case .replayedAll(let id):
            return "画布 \(id) 没有索引，已用事件流全量重建"
        case .skippedCorruptLines(let id, let count):
            return "画布 \(id) 有 \(count) 行事件损坏，已跳过"
        }
    }
}

/// 从投影反推事件流用：把内存状态翻译成"等价的一段历史"。
/// 只给"JSONL 丢了但库还在"这一条路用，因此每条实体独立 ChangeSet——
/// 它们本来就不是一次用户操作，合在一起撤销语义会变得莫名其妙。
enum JournalRecovery {
    static func synthesize(
        state: CanvasState,
        canvas canvasID: CanvasID,
        now: Date
    ) -> [Event] {
        guard let canvas = state.canvases[canvasID] else { return [] }
        var events: [Event] = []
        var seq = 0
        func next() -> Int { seq += 1; return seq }

        events.append(Event(seq: next(), ts: now, cs: UUID(), origin: .human, op: .canvasCreate(canvas)))

        for block in state.blocks(in: canvasID) {
            let source = block.sourceID.flatMap { state.sources[$0] }
            events.append(Event(seq: next(), ts: now, cs: UUID(), origin: .human, op: .blockAdd(block, source)))
        }
        for relation in state.relations(in: canvasID) {
            events.append(Event(seq: next(), ts: now, cs: UUID(), origin: .human, op: .relationAdd(relation)))
        }

        // 跨画布关联只把 from == 本画布 的写回本流（to 形态的归对方流，不重复）
        for link in state.canvasLinks.values.filter({ $0.from == canvasID }).sorted(by: { $0.id.raw.uuidString < $1.id.raw.uuidString }) {
            events.append(Event(seq: next(), ts: now, cs: UUID(), origin: .human, op: .canvasLink(link)))
        }

        let tags = state.tags(of: canvasID)
        if !tags.isEmpty {
            for tag in tags {
                events.append(Event(seq: next(), ts: now, cs: UUID(), origin: .human, op: .tagCreate(tag)))
            }
            events.append(Event(seq: next(), ts: now, cs: UUID(), origin: .human, op: .tagsSet(canvasID, tags.map(\.id))))
        }
        return events
    }
}
