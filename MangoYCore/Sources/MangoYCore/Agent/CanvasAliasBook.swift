import Foundation

/// 画布级稳定别名表（P3 §4.2）：块**第一次出现在事件流**时拿号，删除/撤销都不回收。
///
/// 为什么不用每轮按位置重排的 `bN`：`b3` 在上一轮指"阶段"，下一轮删掉一块后就成了"风险" ——
/// 历史对话里写的 `b3 · 改短` 全对不上号，模型也会拿旧编号改错块。
/// 由事件流派生（不落第二份文件）：`blockAdd` 的顺序就是编号顺序。
public struct CanvasAliasBook: Hashable, Sendable {
    private var aliasByID: [BlockID: String] = [:]
    private var idByAlias: [String: BlockID] = [:]
    private var nextIndex = 1

    public init() {}

    public init(events: [Event]) {
        ingest(events)
    }

    /// 从一段事件里收块号（撤销/删除不去号 —— 号只增不减）
    public mutating func ingest(_ events: [Event]) {
        for event in events {
            if case .blockAdd(let block, _) = event.op {
                assign(block.id)
            }
        }
    }

    @discardableResult
    public mutating func assign(_ id: BlockID) -> String {
        if let existing = aliasByID[id] { return existing }
        let alias = "b\(nextIndex)"
        nextIndex += 1
        aliasByID[id] = alias
        idByAlias[alias] = id
        return alias
    }

    public func alias(for id: BlockID) -> String? { aliasByID[id] }
    public func id(for alias: String) -> BlockID? { idByAlias[alias] }
    public var count: Int { aliasByID.count }
    /// 下一个将会分配的编号（同步给本轮 `CanvasAliasTable` 用）
    public var nextAliasNumber: Int { nextIndex }
    /// alias → BlockID（同步给本轮 `CanvasAliasTable` 用）
    public var mapping: [String: BlockID] { idByAlias }
}
