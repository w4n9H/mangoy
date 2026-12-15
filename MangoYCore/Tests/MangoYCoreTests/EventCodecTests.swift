import XCTest
@testable import MangoYCore

/// 事件编解码：JSONL 是真相（D1），所以**每个 op 都必须往返无损**，否则重放就丢内容。
@MainActor
final class EventCodecTests: XCTestCase {
    /// 跑一段覆盖全部 op 的脚本，再把每一条事件编码→解码比对。
    private func scriptedEvents() throws -> [Event] {
        let store = TestRig.store()
        let canvas = try TestRig.canvas(store, title: "编码画布")
        try store.apply(.renameCanvas(canvas, "改了名"), now: TestRig.t0)
        try store.apply(.resizeCanvas(canvas, Size(width: 2100, height: 1500)), now: TestRig.t0)

        let source = Source(kind: .web, title: "参考网页", url: "https://example.com/a?b=1", capturedAt: TestRig.t0)
        let summary = try store.apply(
            .addBlock(
                canvas: canvas,
                kind: .webSummary,
                frame: Frame(x: 100, y: 100, width: 320, height: 180),
                title: "摘要标题",
                text: "正文内容",
                source: source
            ),
            now: TestRig.t0
        )
        let blockID = BlockID(raw: try XCTUnwrap(summary.newID))
        try store.apply(.renameBlockTitle(blockID, "新标题"), now: TestRig.t0)
        try store.apply(.updateBlockText(blockID, "改过的正文"), now: TestRig.t0)

        let second = try TestRig.block(store, canvas: canvas, frame: Frame(x: 600, y: 100, width: 320, height: 180))
        try store.apply(.setFrames([FrameUpdate(id: second, frame: Frame(x: 600, y: 400, width: 320, height: 180))]), now: TestRig.t0)

        let group = try TestRig.block(
            store,
            canvas: canvas,
            frame: Frame(x: 60, y: 60, width: 900, height: 600),
            kind: .group
        )
        try store.apply(.setGroup(blocks: [blockID, second], group: group), now: TestRig.t0)

        let relation = try store.apply(
            .addRelation(from: blockID, to: second, label: .contrasts, bidirectional: true),
            now: TestRig.t0
        )
        let relationID = RelationID(raw: try XCTUnwrap(relation.newID))
        try store.apply(.deleteRelation(relationID), now: TestRig.t0)
        try store.apply(.setCanvasTags(canvas, ["知识管理", "Agent"]), now: TestRig.t0)
        let tags = store.tags(of: canvas)
        if let agent = tags.first(where: { $0.name == "Agent" }), let knowledge = tags.first(where: { $0.name == "知识管理" }) {
            try store.apply(.renameTag(agent.id, "Agent 模式"), now: TestRig.t0)
            try store.apply(.mergeTags(from: agent.id, into: knowledge.id), now: TestRig.t0)
        }
        try store.apply(.archiveCanvas(canvas, true), now: TestRig.t0)
        try store.apply(.deleteBlocks([second]), now: TestRig.t0)
        try store.undo(canvas, now: TestRig.t0)
        try store.redo(canvas, now: TestRig.t0)

        return store.events(of: canvas)
    }

    func testEveryEventRoundTrips() throws {
        let events = try scriptedEvents()
        XCTAssertGreaterThan(events.count, 12, "脚本应覆盖到全部 op 类型")

        let kinds = Set(events.map(\.op.name))
        for expected in [
            "canvas.create", "canvas.rename", "canvas.resize", "canvas.archive",
            "block.add", "block.title", "block.text", "block.frames", "block.group", "block.delete",
            "relation.add", "relation.delete", "tag.create", "tags.set", "tag.rename", "tag.merge", "undo", "redo",
        ] {
            XCTAssertTrue(kinds.contains(expected), "脚本漏了 \(expected)")
        }

        for event in events {
            let line = try EventCodec.encodeLine(event)
            let decoded = try EventCodec.decodeLine(line)
            XCTAssertEqual(decoded, event, "往返丢了内容: \(line)")
        }
    }

    func testLineShapeIsGrepFriendly() throws {
        let events = try scriptedEvents()
        let frameEvent = try XCTUnwrap(events.first { $0.op.name == "block.frames" })
        let line = try EventCodec.encodeLine(frameEvent)

        XCTAssertTrue(line.contains("\"op\":\"block.frames\""))
        XCTAssertTrue(line.contains("\"payload\":"))
        XCTAssertTrue(line.contains("\"origin\":\"human\""))
        // 帧写成 [x,y,w,h]，与 docs/P1 §5.2 的例子一致
        XCTAssertTrue(line.contains("600,400,320,180"), "帧应序列化成 [x,y,w,h]: \(line)")
    }

    func testOriginEncodesAgent() throws {
        let event = Event(
            seq: 1,
            ts: TestRig.t0,
            cs: UUID(),
            origin: .agent(session: UUID(uuidString: "11111111-2222-3333-4444-555555555555")!),
            op: .blockText(BlockID(), "x")
        )
        let line = try EventCodec.encodeLine(event)
        XCTAssertTrue(line.contains("agent:11111111-2222-3333-4444-555555555555"))
        XCTAssertEqual(try EventCodec.decodeLine(line), event)
    }

    /// 手写字面量解码：守住"外部工具生成的 JSONL 也能读"（P1.5 恢复、P2 Agent 写日志都靠这条）。
    func testHandWrittenLineDecodes() throws {
        let line = """
        {"seq":7,"ts":"2026-12-14T10:02:11.312Z","cs":"0F0E0D0C-0B0A-0908-0706-050403020100","origin":"human",\
        "op":"block.frames","payload":{"blocks":[["A1B2C3D4-0000-0000-0000-000000000001",[10,20,320,180]]]}}
        """
        let event = try EventCodec.decodeLine(line)
        XCTAssertEqual(event.seq, 7)
        XCTAssertEqual(event.cs, UUID(uuidString: "0F0E0D0C-0B0A-0908-0706-050403020100"))
        guard case .blockFrames(let updates) = event.op else {
            return XCTFail("期望 blockFrames")
        }
        XCTAssertEqual(updates.count, 1)
        XCTAssertEqual(updates[0].frame, Frame(x: 10, y: 20, width: 320, height: 180))
    }
}
