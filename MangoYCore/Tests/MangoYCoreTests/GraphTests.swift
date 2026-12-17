import XCTest
@testable import MangoYCore

/// P4 §5 / §9.1 #5–#6：图谱快照派生与确定性布局
@MainActor
final class GraphTests: XCTestCase {
    func testGraphDerivesSharedAndExplicitEdges() throws {
        let store = TestRig.store()
        let a = try TestRig.canvas(store, title: "A")
        let b = try TestRig.canvas(store, title: "B")
        let c = try TestRig.canvas(store, title: "C")
        try store.apply(.setCanvasTags(a, ["方法论", "知识管理"]), now: TestRig.t0)
        try store.apply(.setCanvasTags(b, ["知识管理", "方法论"]), now: TestRig.t0)
        try store.apply(.setCanvasTags(c, ["其他"]), now: TestRig.t0)
        try store.apply(.linkCanvases(from: a, to: b, label: .cites, bidirectional: false), now: TestRig.t0)
        try store.apply(.linkCanvases(from: a, to: c, label: .extends, bidirectional: false), now: TestRig.t0)

        let snapshot = CanvasGraph.snapshot(store: store)
        XCTAssertEqual(snapshot.nodes.count, 3)

        // 共享 2 个标签 → 只有 1 条虚线，tags 含两个名字
        let sharedAB = snapshot.edges.filter {
            if case .shared = $0.kind { return Set([$0.from, $0.to]) == Set([a, b]) }
            return false
        }
        XCTAssertEqual(sharedAB.count, 1)
        if case .shared(let tags) = sharedAB.first?.kind {
            XCTAssertEqual(tags, ["方法论", "知识管理"])
        } else {
            XCTFail("应为共享标签虚线")
        }
        // 同一对画布同时有实线 + 虚线
        let explicitAB = snapshot.edges.filter {
            if case .explicit(let link) = $0.kind { return link.from == a && link.to == b }
            return false
        }
        XCTAssertEqual(explicitAB.count, 1)
        let allAB = snapshot.edges.filter { Set([$0.from, $0.to]) == Set([a, b]) }
        XCTAssertEqual(allAB.count, 2, "实线 + 虚线两条")

        // 标签过滤：只剩带该标签的节点，跨边界的实线一起消失
        let tagOther = try XCTUnwrap(store.tags(of: c).first?.id)
        let scoped = CanvasGraph.snapshot(store: store, scope: GraphScope(tag: tagOther))
        XCTAssertEqual(scoped.nodes.map(\.canvas), [c])
        XCTAssertTrue(scoped.edges.isEmpty, "跨过滤外的边不画")

        let tagMain = try XCTUnwrap(store.tags(of: a).first(where: { $0.name == "知识管理" })?.id)
        let scopedMain = CanvasGraph.snapshot(store: store, scope: GraphScope(tag: tagMain))
        XCTAssertEqual(Set(scopedMain.nodes.map(\.canvas)), Set([a, b]))
        XCTAssertEqual(scopedMain.edges.count, 2)

        // 归档画布不出现
        try store.apply(.archiveCanvas(c, true), now: TestRig.t0)
        let afterArchive = CanvasGraph.snapshot(store: store)
        XCTAssertEqual(Set(afterArchive.nodes.map(\.canvas)), Set([a, b]))
        XCTAssertFalse(afterArchive.edges.contains { $0.from == c || $0.to == c })
    }

    func testGraphLayoutIsDeterministicBoundedAndSpaced() throws {
        let store = TestRig.store()
        var ids: [CanvasID] = []
        for index in 0..<20 {
            ids.append(try TestRig.canvas(store, title: "画布 \(index)"))
        }
        // 加一些边让力导向真的动起来
        try store.apply(.setCanvasTags(ids[0], ["共享"]), now: TestRig.t0)
        try store.apply(.setCanvasTags(ids[1], ["共享"]), now: TestRig.t0)
        for index in 0..<8 {
            try store.apply(
                .linkCanvases(from: ids[index], to: ids[index + 1], label: .supports, bidirectional: false),
                now: TestRig.t0
            )
        }
        let snapshot = CanvasGraph.snapshot(store: store)
        XCTAssertEqual(snapshot.nodes.count, 20)

        let first = CanvasGraph.layout(snapshot)
        let second = CanvasGraph.layout(snapshot)
        XCTAssertEqual(first, second, "同输入两次 layout 结果逐点相等")
        XCTAssertEqual(first.count, 20)

        let points = Array(first.values)
        for point in points {
            XCTAssertTrue(point.x.isFinite && point.y.isFinite, "不能有 NaN/无穷")
            XCTAssertLessThanOrEqual(abs(point.x), CanvasGraph.layoutLimit)
            XCTAssertLessThanOrEqual(abs(point.y), CanvasGraph.layoutLimit)
        }
        for i in points.indices {
            for j in (i + 1)..<points.count {
                let dx = points[i].x - points[j].x
                let dy = points[i].y - points[j].y
                let dist = sqrt(dx * dx + dy * dy)
                XCTAssertGreaterThanOrEqual(
                    dist, CanvasGraph.minNodeDistance - 0.5,
                    "节点 \(i) 与 \(j) 距离 \(dist) 小于最小间距"
                )
            }
        }
    }

    func testGraphLayoutHandlesSingleNodeAndNoEdges() throws {
        let store = TestRig.store()
        let a = try TestRig.canvas(store, title: "A")
        let single = CanvasGraph.snapshot(store: store)
        let singlePositions = CanvasGraph.layout(single)
        XCTAssertEqual(singlePositions.count, 1)
        XCTAssertNotNil(singlePositions[a])

        _ = try TestRig.canvas(store, title: "B")
        let noEdges = CanvasGraph.snapshot(store: store)
        XCTAssertTrue(noEdges.edges.isEmpty)
        let positions = CanvasGraph.layout(noEdges)
        XCTAssertEqual(positions.count, 2)
        let p = Array(positions.values)
        let distance = sqrt(pow(p[0].x - p[1].x, 2) + pow(p[0].y - p[1].y, 2))
        XCTAssertGreaterThanOrEqual(distance, CanvasGraph.minNodeDistance - 0.5)

        // pinned 节点钉在拖到的位置，其余仍需满足最小间距
        let pinned = [a: CGPoint(x: 250, y: -40)]
        let withPinned = CanvasGraph.layout(noEdges, pinned: pinned)
        XCTAssertEqual(withPinned[a], CGPoint(x: 250, y: -40))
        let other = try XCTUnwrap(withPinned.first { $0.key != a }?.value)
        let d = sqrt(pow(other.x - 250, 2) + pow(other.y + 40, 2))
        XCTAssertGreaterThanOrEqual(d, CanvasGraph.minNodeDistance - 0.5)
    }

    /// 少而互不相连的画布不能摊成一张大网：适应内容后节点要还看得清。
    @MainActor
    func testSparseGraphStaysCompact() throws {
        let store = TestRig.store()
        for index in 0..<4 {
            _ = try TestRig.canvas(store, title: "画布 \(index)")
        }
        let snapshot = CanvasGraph.snapshot(store: store)
        XCTAssertTrue(snapshot.edges.isEmpty)
        let positions = Array(CanvasGraph.layout(snapshot).values)
        var maxDistance: CGFloat = 0
        for i in positions.indices {
            for j in (i + 1)..<positions.count {
                let dx = positions[i].x - positions[j].x
                let dy = positions[i].y - positions[j].y
                maxDistance = max(maxDistance, sqrt(dx * dx + dy * dy))
            }
        }
        XCTAssertLessThanOrEqual(
            maxDistance, CanvasGraph.minNodeDistance * 4,
            "4 个无边节点最远 \(maxDistance)，应 ≤ \(CanvasGraph.minNodeDistance * 4)"
        )
    }
}
