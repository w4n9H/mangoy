import Foundation

/// P3 §6.1：启动时把"开过但没收尾"的轮次收口（kill -9 恢复）。
/// 一次运行一个画布；合成 finish 追加回 trace 文件后，下次读不再是 interrupted（幂等）。
public enum AgentRecovery {
    public struct Recovery: Equatable, Sendable {
        public enum Action: Equatable, Sendable {
            /// 该轮没写出任何画布事件：只补合成 finish
            case finishOnly
            /// 有 agent cs 且是撤销栈顶：已追加 `.undo(cs)`
            case undone
            /// 有 agent cs 但不在栈顶：不替人动别的步，只补 finish 写明
            case leftInPlace
        }

        public let canvas: CanvasID
        public let turnID: UUID
        public let changeSetID: UUID?
        public let action: Action
    }

    static let noEventsOutput = "上次异常退出，没来得及改画布"
    static let undoneOutput = "上次异常退出，这一轮的改动已撤回"
    static let leftInPlaceOutput = "上次异常退出，这一轮的改动还在，没有自动撤回"

    /// 在所有画布上扫描 `pendingStarts` 逐个收口。写盘失败的那一轮保持 interrupted，下次再试。
    @MainActor
    @discardableResult
    public static func recover(
        store: CanvasStore,
        traceStore: AgentTraceStore,
        now: Date = Date()
    ) -> [Recovery] {
        var recovered: [Recovery] = []
        for canvas in store.canvases(includingArchived: true) {
            let pending = traceStore.read(canvas.id).pendingStarts
            guard !pending.isEmpty else { continue }
            for start in pending {
                if let item = recover(start: start, canvas: canvas.id, store: store,
                                      traceStore: traceStore, now: now) {
                    recovered.append(item)
                }
            }
        }
        return recovered
    }

    @MainActor
    private static func recover(
        start: TraceStart,
        canvas: CanvasID,
        store: CanvasStore,
        traceStore: AgentTraceStore,
        now: Date
    ) -> Recovery? {
        // 这一轮写画布的那条 ChangeSet：事件流里 origin.session == TurnID 的第一条
        let changeSet = store.events(of: canvas)
            .first { $0.origin == .agent(session: start.runID) }?.cs
        let action: Recovery.Action
        let output: String
        if let cs = changeSet {
            if store.isUndone(cs, canvasID: canvas) {
                // 上一轮恢复已经撤了、只是 finish 没落成：不再撤第二次
                action = .undone
                output = undoneOutput
            } else if store.isUndoable(cs, canvasID: canvas) {
                guard (try? store.undo(target: cs, canvasID: canvas, now: now)) != nil else { return nil }
                action = .undone
                output = undoneOutput
            } else {
                action = .leftInPlace
                output = leftInPlaceOutput
            }
        } else {
            action = .finishOnly
            output = noEventsOutput
        }
        let run = TraceRun(
            id: start.runID,
            startedAt: start.startedAt,
            seconds: max(0, now.timeIntervalSince(start.startedAt)),
            entries: [.input(start.input), .output(output, failed: true)],
            changeSetID: changeSet,
            outcome: .interrupted
        )
        guard (try? traceStore.append(run, canvas: canvas)) != nil else { return nil }
        return Recovery(canvas: canvas, turnID: start.runID, changeSetID: changeSet, action: action)
    }
}
