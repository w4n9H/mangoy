import Foundation

/// P2a §7 增量排版：**只动被改的那块所在列**，跨列与上方一律不碰。
///
/// 模型不给坐标（D2），位置全在这里算：改长 → 同列下方整列下推 delta；改短 → 不自动上提
/// （保留用户手摆的位置，留白可接受）；新增 → 插 `after` 同列下方并让下方让位，该列放不下就另起一列，
/// 右边也没位置则返回 nil（调用方报 `outside_canvas`）。
public enum IncrementalLayout {
    public static let gap: CGFloat = 36
    public static let columnGap: CGFloat = 60
    public static let defaultWidth: CGFloat = 360
    public static let defaultHeight: CGFloat = 120
    static let margin: CGFloat = 80

    /// 文本高度变化后的重排结果（`updates` 一次 `setFrames` 写回，仍是同一个 ChangeSet）。
    public struct Settle: Hashable, Sendable {
        public var updates: [FrameUpdate]
        public var pushed: [BlockID]
        public var overflowed: Bool
        public var height: CGFloat
    }

    /// 新块的落位 + 被让位的下方块。
    public struct Placement: Hashable, Sendable {
        public var frame: Frame
        public var shifts: [FrameUpdate]
        public var overflowed: Bool
    }

    public static func settle(block id: BlockID, newHeight: CGFloat, in snapshot: CanvasSnapshot) -> Settle? {
        guard let item = snapshot.item(id) else { return nil }
        let height = max(newHeight, Frame.minHeight)
        let delta = height - item.frame.height
        var updates: [FrameUpdate] = []
        var pushed: [BlockID] = []
        var overflowed = false

        if abs(delta) > 0.5 {
            updates.append(FrameUpdate(id: id, frame: Frame(x: item.frame.x, y: item.frame.y,
                                                            width: item.frame.width, height: height)))
        }
        if delta > 0.5 {
            for other in below(item, in: snapshot) {
                var frame = other.frame
                frame.y += delta
                if frame.maxY > snapshot.size.height {
                    frame.y = max(snapshot.size.height - frame.height, 0)
                    overflowed = true
                }
                updates.append(FrameUpdate(id: other.id, frame: frame))
                pushed.append(other.id)
            }
        }
        return Settle(updates: updates, pushed: pushed, overflowed: overflowed, height: height)
    }

    /// 新块放哪儿：`after` 同列下方（下方块让位）；没给 `after` 就接在最低那块下面；
    /// 该列到底了就另起一列；右边也放不下返回 nil。
    public static func placeNewBlock(after: BlockID?, in snapshot: CanvasSnapshot) -> Placement? {
        let width = after.flatMap { snapshot.item($0)?.frame.width } ?? defaultWidth
        let height = defaultHeight
        let top = margin
        guard let anchor = after.flatMap({ snapshot.item($0) }) ?? snapshot.items.max(by: { $0.frame.maxY < $1.frame.maxY }) else {
            return Placement(frame: Frame(x: margin, y: top, width: width, height: height), shifts: [], overflowed: false)
        }
        let y = anchor.frame.maxY + gap
        if y + height <= snapshot.size.height {
            var shifts: [FrameUpdate] = []
            var overflowed = false
            for other in below(anchor, in: snapshot) where other.frame.y >= anchor.frame.maxY - 0.5 {
                var frame = other.frame
                frame.y = max(frame.y + height + gap, y + height + gap)
                if frame.maxY > snapshot.size.height {
                    frame.y = max(snapshot.size.height - frame.height, 0)
                    overflowed = true
                }
                shifts.append(FrameUpdate(id: other.id, frame: frame))
            }
            return Placement(frame: Frame(x: anchor.frame.x, y: y, width: width, height: height),
                             shifts: shifts, overflowed: overflowed)
        }
        let maxX = snapshot.items.map(\.frame.maxX).max() ?? anchor.frame.maxX
        let x = maxX + columnGap
        guard x + width <= snapshot.size.width else { return nil }
        return Placement(frame: Frame(x: x, y: top, width: width, height: height), shifts: [], overflowed: false)
    }

    /// 同列（x 相同）且在 `item` 下方（y 更大）的块，从上到下。
    static func below(_ item: CanvasSnapshot.Item, in snapshot: CanvasSnapshot) -> [CanvasSnapshot.Item] {
        snapshot.items
            .filter { $0.id != item.id && abs($0.frame.x - item.frame.x) < 1 && $0.frame.y > item.frame.y }
            .sorted { $0.frame.y < $1.frame.y }
    }
}
