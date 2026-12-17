import Foundation
import MangoYCore

/// 把一份 `DraftComposer.Plan` 落成一张画布（P2 §5.1 / §5.2）。
///
/// 三条不能违反：
/// 1. **一条 ChangeSet**：建画布 + n 块 + m 关系 + 标签全在一个回合里，一次 ⌘Z 撤整轮；
/// 2. **两趟量高**：第一趟用估算高度落块，块视图量出真实高度后**一次 setFrames** 追加进同一个 ChangeSet；
/// 3. **失败不留半成品**：命令层抛错时 store 已经回滚（`applyTurn` 内部 rebuild），这里不补写任何东西。
@MainActor
enum AgentInstaller {

    struct Installed {
        var canvas: CanvasID
        var changeSet: UUID
        var blocks: [BlockID]
    }

    /// 第一趟：估算高度落块。`into` 给一张**已存在的空画布**时写进它（改标题，不另建一张）；
    /// 为 nil 才新建画布。
    static func install(_ plan: DraftComposer.Plan,
                        sources: [DraftSource],
                        origin: Origin,
                        intent: String?,
                        into existing: CanvasID? = nil,
                        model: WorkspaceModel) -> Installed? {
        var blockIDs: [BlockID] = []
        var canvasID: CanvasID?
        var changeSetID: UUID?

        let result = model.applyTurn(origin: origin, intent: intent) { turn in
            let canvas: CanvasID
            if let existing {
                try turn.useCanvas(existing, title: plan.title)
                canvas = existing
            } else {
                canvas = try turn.createCanvas(title: plan.title, size: plan.size)
            }
            canvasID = canvas

            let records = sources.map { draft in
                Source(kind: draft.kind == .web ? .web : .file,
                       title: draft.title,
                       url: draft.url,
                       path: draft.localPath)
            }

            for (index, block) in plan.blocks.enumerated() {
                let frame = plan.layout.frames[min(index, max(plan.layout.frames.count - 1, 0))]
                let source = block.sourceIndex.flatMap { records.indices.contains($0) ? records[$0] : nil }
                let id = try turn.addBlock(kind: block.kind, frame: frame,
                                           title: block.title, text: block.text, source: source)
                blockIDs.append(id)
                if block.style != .default {
                    try turn.setStyle(block.style, for: id)
                }
            }

            for relation in plan.relations
            where blockIDs.indices.contains(relation.from) && blockIDs.indices.contains(relation.to) {
                try turn.addRelation(from: blockIDs[relation.from],
                                     to: blockIDs[relation.to],
                                     label: relation.label)
            }

            if !plan.tags.isEmpty {
                try turn.setTags(plan.tags)
            }
        }

        guard let result, let canvas = canvasID else { return nil }
        changeSetID = result.changeSet.id
        model.selectedCanvas = canvas
        model.selection = []
        model.editingBlock = nil
        return Installed(canvas: canvas, changeSet: changeSetID ?? result.changeSet.id, blocks: blockIDs)
    }

    /// 第二趟的结果：写没写回去 + 版面有没有溢出画布（溢出要提示，块会被夹在界内且可能重叠）
    struct Measured {
        var applied: Bool
        var overflowed: Bool
    }

    /// 第二趟：收齐实测高度 → 重排 y → **一次** `setFrames`（追加进同一 ChangeSet）。
    ///
    /// 只有一两个块量回来也照写：排版器会用实测值重排已知的那些，未测的退回估算 ——
    /// 比"等不到就永不写"好，也比每块一发命令（拆成 n 步撤销）好。
    @discardableResult
    static func applyMeasured(_ heights: [BlockID: CGFloat],
                              plan: DraftComposer.Plan,
                              installed: Installed,
                              origin: Origin,
                              model: WorkspaceModel) -> Measured {
        guard !heights.isEmpty else {
            return Measured(applied: false, overflowed: plan.layout.overflowed)
        }
        // 未测到的块退回第一趟的估算高度（不拿 0 顶替：0 会把整列顶上去）
        let measured = installed.blocks.enumerated().map { index, id in
            heights[id] ?? plan.layout.frames[min(index, plan.layout.frames.count - 1)].height
        }
        let repacked = CanvasLayoutPacker.pack(sections: plan.sections,
                                               canvas: plan.size,
                                               measuredHeights: measured)
        let updates = zip(installed.blocks, repacked.frames).map { FrameUpdate(id: $0, frame: $1) }
        let applied = model.continueTurn(installed.changeSet, canvas: installed.canvas, origin: origin) { turn in
            try turn.setFrames(updates)
        }
        // 两趟都可能溢出：实测通常比估算高，只报第一趟会漏
        return Measured(applied: applied, overflowed: repacked.overflowed || plan.layout.overflowed)
    }
}

// MARK: - 假素材（P2.4 的可见验收：不走网络也能看排版）

/// `MANGOY_FAKE_DRAFT=1` 时用一份手写 draft 铺一张画布：
/// 验的是**排版 + 两趟量高 + 一次撤销**，不碰网络、不碰 key。
@MainActor
enum FakeDraft {
    static var isEnabled: Bool { ProcessInfo.processInfo.environment["MANGOY_FAKE_DRAFT"] == "1" }

    private static let json = """
    {"title":"并发不是并行","tags":["Swift","并发"],
     "sections":[
      {"text":"# 并发不是并行\\n并发是**结构**问题，并行是**硬件**问题。把两者混为一谈，就会在单核上写出自以为很快的代码。","shape":"card","tint":"violet","role":"lead"},
      {"text":"## actor 把状态关起来\\n跨 actor 只能发消息；同一个 actor 内部才谈得上「改状态」。","shape":"card","tint":"sky","role":"point"},
      {"text":"## Sendable 是通行证\\n`Sendable` 检查的是能不能跨隔离域传值，不是线程安全标签。","shape":"note","tint":"sand","role":"point"},
      {"text":"## TaskGroup 适合扇出\\n一批互不依赖的请求用 `withTaskGroup`；有顺序依赖就老老实实 `await`。","shape":"card","tint":"sage","role":"detail"},
      {"text":"## 结论\\n先想清楚哪些状态要隔离，再决定开多少并发 —— 顺序反了，调试成本会翻倍。","shape":"card","tint":"rose","role":"claim"},
      {"text":"来源：Swift 官方并发文档 · example.com/concurrency","shape":"quote","tint":"plain","role":"citation"}
     ],
     "relations":[
      {"from":1,"to":0,"label":"supports"},
      {"from":2,"to":0,"label":"supports"},
      {"from":2,"to":1,"label":"extends"},
      {"from":4,"to":0,"label":"cites"}
     ]}
    """

    static func installIfNeeded(_ model: WorkspaceModel) {
        guard isEnabled, model.store.blocks(in: model.selectedCanvas ?? CanvasID()).isEmpty else { return }
        let check = CanvasDraftValidator.validate(json)
        guard let draft = check.draft else { return }
        let sources = [DraftSource(kind: .web, title: "Swift 并发文档", url: "https://example.com/concurrency")]
        let plan = DraftComposer.plan(draft, sources: sources)
        let origin = Origin.agent(session: UUID())
        guard let installed = AgentInstaller.install(plan, sources: sources,
                                                     origin: origin, intent: "整理「并发不是并行」",
                                                     model: model) else { return }
        model.needsInitialFit = true

        // 第二趟：块视图量出真实高度后一次 setFrames；1.5s 没量齐就拿已有的
        let collector = HeightCollector()
        model.measureSink = { id, height in
            collector.heights[id] = height
            guard collector.heights.count >= installed.blocks.count else { return }
            model.measureSink = nil
            finish(collector, plan: plan, installed: installed, origin: origin, model: model)
        }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.5))
            guard model.measureSink != nil else { return }
            model.measureSink = nil
            finish(collector, plan: plan, installed: installed, origin: origin, model: model)
        }
    }

    private static func finish(_ collector: HeightCollector,
                               plan: DraftComposer.Plan,
                               installed: AgentInstaller.Installed,
                               origin: Origin,
                               model: WorkspaceModel) {
        AgentInstaller.applyMeasured(collector.heights, plan: plan, installed: installed,
                                     origin: origin, model: model)
        model.fit()
    }

    private final class HeightCollector {
        var heights: [BlockID: CGFloat] = [:]
    }
}
