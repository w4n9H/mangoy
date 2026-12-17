import CoreGraphics
import Foundation

/// P4 §5：图谱面的过滤范围。默认只含非归档画布；可按标签与标题词收窄。
public struct GraphScope: Hashable, Sendable {
    public var tag: TagID?
    public var archived: Bool
    /// 节点标题过滤（即时、纯字符串，不走 FTS）
    public var titleQuery: String

    public init(tag: TagID? = nil, archived: Bool = false, titleQuery: String = "") {
        self.tag = tag
        self.archived = archived
        self.titleQuery = titleQuery
    }
}

/// 图谱节点 = 一张画布。只带摘要，不带块内容缩略。
public struct GraphNode: Hashable, Sendable, Identifiable {
    public var id: CanvasID { canvas }
    public let canvas: CanvasID
    public let title: String
    public let blockCount: Int
    /// 标签名（按名字排序）
    public let tags: [String]
    public let updatedAt: Date
    public let archived: Bool

    public init(
        canvas: CanvasID,
        title: String,
        blockCount: Int,
        tags: [String],
        updatedAt: Date,
        archived: Bool = false
    ) {
        self.canvas = canvas
        self.title = title
        self.blockCount = blockCount
        self.tags = tags
        self.updatedAt = updatedAt
        self.archived = archived
    }
}

/// 图谱边：实线 = 用户显式建立的 `CanvasLink`；虚线 = 共享标签派生。
public struct GraphEdge: Hashable, Sendable, Identifiable {
    public enum Kind: Hashable, Sendable {
        case explicit(CanvasLink)
        case shared(tags: [String])
    }

    public let from: CanvasID
    public let to: CanvasID
    public let kind: Kind

    public init(from: CanvasID, to: CanvasID, kind: Kind) {
        self.from = from
        self.to = to
        self.kind = kind
    }

    public var id: String {
        let pair = "\(from.raw.uuidString)>\(to.raw.uuidString)"
        switch kind {
        case .explicit(let link):
            return "e:\(pair):\(link.id.raw.uuidString):\(link.label.rawValue)"
        case .shared(let tags):
            return "s:\(pair):\(tags.joined(separator: ","))"
        }
    }

    public var isExplicit: Bool {
        if case .explicit = kind { return true }
        return false
    }
}

public struct GraphSnapshot: Hashable, Sendable {
    /// 按画布 id 排序，保证同输入同顺序
    public let nodes: [GraphNode]
    /// 先虚线（贴底）后实线（浮上层），组内按端点/id 排序
    public let edges: [GraphEdge]

    public init(nodes: [GraphNode], edges: [GraphEdge]) {
        self.nodes = nodes
        self.edges = edges
    }

    public func node(_ canvas: CanvasID) -> GraphNode? {
        nodes.first { $0.canvas == canvas }
    }

    /// 选中某节点时，与它相连的边
    public func edges(touching canvas: CanvasID) -> [GraphEdge] {
        edges.filter { $0.from == canvas || $0.to == canvas }
    }
}

/// 图谱的纯函数部分：算快照 + 确定性力导向布局。UI 只负责画。
@MainActor
public enum CanvasGraph {
    /// 节点间距下限（节点约 128×44pt，留出可读间隙）
    public static let minNodeDistance: CGFloat = 140
    /// 布局坐标的安全范围（防止数值发散；20–30 节点远小于它）
    public static let layoutLimit: CGFloat = 1600

    // MARK: - 快照

    public static func snapshot(store: CanvasStore, scope: GraphScope = GraphScope()) -> GraphSnapshot {
        let query = scope.titleQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        var included: [(canvas: Canvas, tags: [Tag])] = []

        for canvas in store.canvases(includingArchived: scope.archived) {
            let tags = store.tags(of: canvas.id)
            if let tag = scope.tag, !tags.contains(where: { $0.id == tag }) { continue }
            if !query.isEmpty, !canvas.title.localizedCaseInsensitiveContains(query) { continue }
            included.append((canvas, tags.sorted { $0.name < $1.name }))
        }
        included.sort { $0.canvas.id.raw.uuidString < $1.canvas.id.raw.uuidString }

        var nodes: [GraphNode] = []
        var tagSets: [CanvasID: Set<TagID>] = [:]
        for item in included {
            nodes.append(GraphNode(
                canvas: item.canvas.id,
                title: item.canvas.title,
                blockCount: store.blocks(in: item.canvas.id).count,
                tags: item.tags.map(\.name),
                updatedAt: item.canvas.updatedAt,
                archived: item.canvas.archived
            ))
            tagSets[item.canvas.id] = Set(item.tags.map(\.id))
        }

        let nodeIDs = Set(nodes.map(\.canvas))
        var edges: [GraphEdge] = []

        // 虚线：非归档且有共享标签的画布对，多个共享标签合并成一条
        for i in nodes.indices {
            for j in (i + 1)..<nodes.count {
                let a = nodes[i].canvas
                let b = nodes[j].canvas
                let sharedIDs = (tagSets[a] ?? []).intersection(tagSets[b] ?? [])
                guard !sharedIDs.isEmpty else { continue }
                let names = sharedIDs.compactMap { store.state.tags[$0]?.name }.sorted()
                guard !names.isEmpty else { continue }
                edges.append(GraphEdge(from: a, to: b, kind: .shared(tags: names)))
            }
        }

        // 实线：显式关联，两端都必须在当前范围里（跨过滤外的边不画）
        for link in store.canvasLinks() {
            guard nodeIDs.contains(link.from), nodeIDs.contains(link.to) else { continue }
            edges.append(GraphEdge(from: link.from, to: link.to, kind: .explicit(link)))
        }

        edges.sort {
            if $0.isExplicit != $1.isExplicit { return !$0.isExplicit }
            return $0.id < $1.id
        }

        return GraphSnapshot(nodes: nodes, edges: edges)
    }

    // MARK: - 布局（确定性力导向）

    /// 固定 200 轮 Fruchterman-Reingold：斥力 + 边引力 + 向心弱力 + 线性冷却；
    /// 初始位置按 id 排序放在圆上，最后做最小间距分离。`pinned` 的节点只受力不被移动。
    /// 同输入必然同输出（纯函数、无随机、无集合遍历顺序依赖）。
    public static func layout(
        _ snapshot: GraphSnapshot,
        pinned: [CanvasID: CGPoint] = [:]
    ) -> [CanvasID: CGPoint] {
        let ids = snapshot.nodes.map(\.canvas)
        let n = ids.count
        guard n > 0 else { return [:] }
        if n == 1 { return [ids[0]: .zero] }

        let k = minNodeDistance
        var pos = [CGPoint](repeating: .zero, count: n)
        let radius = max(k * 1.2, k / (2 * sin(.pi / CGFloat(n))))
        for i in 0..<n {
            let angle = 2 * CGFloat.pi * CGFloat(i) / CGFloat(n)
            pos[i] = CGPoint(x: cos(angle) * radius, y: sin(angle) * radius)
        }
        for i in 0..<n {
            if let p = pinned[ids[i]] { pos[i] = p }
        }

        var indexByID: [CanvasID: Int] = [:]
        for i in 0..<n { indexByID[ids[i]] = i }
        let links: [(Int, Int)] = snapshot.edges.compactMap { edge in
            guard let a = indexByID[edge.from], let b = indexByID[edge.to], a != b else { return nil }
            return (a, b)
        }

        var temperature = radius * 0.5
        let cooling: CGFloat = 0.95
        // 向心弱力：太弱时没有边的少节点会被斥力推到两三千远，适应内容后整体缩成小点；
        // 1.0 让无边的 4 个节点停在半径约 170（相邻 ≈ 240），密集带边图仍由引力主导。
        let gravity: CGFloat = 1.0
        let limit = layoutLimit

        let iterations = 200
        for _ in 0..<iterations {
            var disp = [CGPoint](repeating: .zero, count: n)

            for i in 0..<n {
                for j in (i + 1)..<n {
                    let dx = pos[i].x - pos[j].x
                    let dy = pos[i].y - pos[j].y
                    let dist = max(sqrt(dx * dx + dy * dy), 0.01)
                    let force = k * k / dist
                    let fx = dx / dist * force
                    let fy = dy / dist * force
                    disp[i].x += fx
                    disp[i].y += fy
                    disp[j].x -= fx
                    disp[j].y -= fy
                }
            }

            for (a, b) in links {
                let dx = pos[a].x - pos[b].x
                let dy = pos[a].y - pos[b].y
                let dist = max(sqrt(dx * dx + dy * dy), 0.01)
                let force = dist * dist / k
                let fx = dx / dist * force
                let fy = dy / dist * force
                disp[a].x -= fx
                disp[a].y -= fy
                disp[b].x += fx
                disp[b].y += fy
            }

            for i in 0..<n {
                disp[i].x -= pos[i].x * gravity
                disp[i].y -= pos[i].y * gravity
            }

            for i in 0..<n where pinned[ids[i]] == nil {
                let dx = disp[i].x
                let dy = disp[i].y
                let len = sqrt(dx * dx + dy * dy)
                guard len > 0.0001 else { continue }
                let step = min(len, temperature)
                var p = CGPoint(
                    x: pos[i].x + dx / len * step,
                    y: pos[i].y + dy / len * step
                )
                p.x = min(max(p.x, -limit), limit)
                p.y = min(max(p.y, -limit), limit)
                pos[i] = p
            }
            temperature *= cooling
        }

        // 最小间距分离：固定轮数，确定性；pinned 节点只推别人
        for _ in 0..<40 {
            var moved = false
            for i in 0..<n {
                for j in (i + 1)..<n {
                    let dx = pos[i].x - pos[j].x
                    let dy = pos[i].y - pos[j].y
                    let dist = sqrt(dx * dx + dy * dy)
                    guard dist < k else { continue }
                    let ux: CGFloat
                    let uy: CGFloat
                    if dist < 0.001 {
                        // 重合时按索引确定方向，保证确定性
                        let angle = CGFloat((i * 37 + j * 17) % 360) * .pi / 180
                        ux = cos(angle)
                        uy = sin(angle)
                    } else {
                        ux = dx / dist
                        uy = dy / dist
                    }
                    let push = (k - dist) / 2 + 0.01
                    let pinnedI = pinned[ids[i]] != nil
                    let pinnedJ = pinned[ids[j]] != nil
                    if pinnedI && pinnedJ { continue }
                    if pinnedI {
                        pos[j].x -= ux * push * 2
                        pos[j].y -= uy * push * 2
                    } else if pinnedJ {
                        pos[i].x += ux * push * 2
                        pos[i].y += uy * push * 2
                    } else {
                        pos[i].x += ux * push
                        pos[i].y += uy * push
                        pos[j].x -= ux * push
                        pos[j].y -= uy * push
                    }
                    moved = true
                }
            }
            if !moved { break }
        }

        var result: [CanvasID: CGPoint] = [:]
        for i in 0..<n {
            if let p = pinned[ids[i]] {
                result[ids[i]] = p
            } else {
                result[ids[i]] = CGPoint(
                    x: min(max(pos[i].x, -limit), limit),
                    y: min(max(pos[i].y, -limit), limit)
                )
            }
        }
        return result
    }
}
