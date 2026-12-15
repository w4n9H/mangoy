import Foundation

/// P6.3 §5.3：五项行为信号的纯函数计算（无 IO、可单测）。
public struct MetricsSummary: Equatable, Sendable {
    public struct Ratio: Equatable, Sendable {
        public let numerator: Int
        public let denominator: Int
        public init(numerator: Int, denominator: Int) {
            self.numerator = numerator
            self.denominator = denominator
        }
        /// 分母为 0 时返回 nil（界面显示「暂无样本」，不用 0 造成误解）
        public var value: Double? {
            guard denominator > 0 else { return nil }
            return Double(numerator) / Double(denominator)
        }
    }

    /// 1. 输入成功转成画布的比例
    public let inputToCanvas: Ratio
    /// 2. 生成后 7 天内继续人工编辑的比例
    public let continuedEditing: Ratio
    /// 3. 多轮修改任务完成率
    public let multiTurnCompletion: Ratio
    /// 4. 检索后跳转到来源的比例
    public let searchToResult: Ratio
    /// 5. 本周（ISO 周）被重新打开的旧画布数
    public let weeklyReopened: Int

    public init(inputToCanvas: Ratio, continuedEditing: Ratio, multiTurnCompletion: Ratio,
                searchToResult: Ratio, weeklyReopened: Int) {
        self.inputToCanvas = inputToCanvas
        self.continuedEditing = continuedEditing
        self.multiTurnCompletion = multiTurnCompletion
        self.searchToResult = searchToResult
        self.weeklyReopened = weeklyReopened
    }
}

public enum MetricsCalculator {
    public static let windowSeconds: TimeInterval = 7 * 24 * 3600
    public static let reeditWindowSeconds: TimeInterval = 7 * 24 * 3600
    public static let undoWindowSeconds: TimeInterval = 24 * 3600

    /// 五项信号（近 7 天窗口；第 5 项按当前 ISO 周）。
    public static func summary(events: [MetricEvent],
                               now: Date = Date(),
                               humanEdits: [MetricHumanEdit] = [],
                               agentTurns: [MetricAgentTurn] = [],
                               undos: [MetricUndo] = [],
                               canvasCreatedAt: [String: Date] = [:],
                               calendar: Calendar = MetricsCalculator.isoCalendar) -> MetricsSummary {
        let windowStart = now.addingTimeInterval(-windowSeconds)
        let recent = events.filter { $0.at >= windowStart && $0.at <= now }

        // 1)
        let submitted = recent.filter { $0.kind == .inputSubmitted }.count
        let generated = recent.filter { $0.kind == .canvasGenerated }
        let inputToCanvas = MetricsSummary.Ratio(numerator: generated.count, denominator: submitted)

        // 2)
        let firstGeneratedAt: [String: Date] = generated.reduce(into: [:]) { acc, event in
            guard let id = event.canvasID else { return }
            if let existing = acc[id], existing <= event.at { return }
            acc[id] = event.at
        }
        let editedCanvasIDs = Set(humanEdits.map(\.canvasID))
        let continuedNumerator = firstGeneratedAt.reduce(0) { count, pair in
            let (canvasID, generatedAt) = pair
            guard editedCanvasIDs.contains(canvasID) else { return count }
            let deadline = generatedAt.addingTimeInterval(reeditWindowSeconds)
            let hasEdit = humanEdits.contains {
                $0.canvasID == canvasID && $0.at > generatedAt && $0.at <= deadline
            }
            return count + (hasEdit ? 1 : 0)
        }
        let continuedEditing = MetricsSummary.Ratio(numerator: continuedNumerator,
                                                    denominator: firstGeneratedAt.count)

        // 3)
        let turns = agentTurns
            .filter { $0.at >= windowStart && $0.at <= now }
            .sorted { $0.at < $1.at }
        var seenCanvases = Set<String>()
        var multiTurnDenominator = 0
        var multiTurnNumerator = 0
        for turn in turns {
            defer { seenCanvases.insert(turn.canvasID) }
            guard seenCanvases.contains(turn.canvasID) else { continue }
            multiTurnDenominator += 1
            guard turn.done else { continue }
            let deadline = turn.at.addingTimeInterval(undoWindowSeconds)
            let undone = undos.contains {
                $0.canvasID == turn.canvasID && $0.at > turn.at && $0.at <= deadline
            }
            if !undone { multiTurnNumerator += 1 }
        }
        let multiTurnCompletion = MetricsSummary.Ratio(numerator: multiTurnNumerator,
                                                       denominator: multiTurnDenominator)

        // 4)
        let submittedSessions = recent.filter { $0.kind == .searchSubmitted }
        let sessionKeys = Set(submittedSessions.map { sessionKey($0) })
        let openedKeys = Set(recent.filter { $0.kind == .resultOpened }.map { sessionKey($0) })
        let jumped = sessionKeys.filter { openedKeys.contains($0) }.count
        let searchToResult = MetricsSummary.Ratio(numerator: jumped, denominator: sessionKeys.count)

        // 5)
        let week = calendar.dateInterval(of: .weekOfYear, for: now)
        var weeklyReopened = 0
        if let week {
            let openedInWeek = Set(events.filter {
                $0.kind == .canvasOpened && $0.at >= week.start && $0.at < week.end
            }.compactMap(\.canvasID))
            weeklyReopened = openedInWeek.filter { id in
                guard let created = canvasCreatedAt[id] else { return false }
                return created < week.start
            }.count
        }

        return MetricsSummary(inputToCanvas: inputToCanvas,
                              continuedEditing: continuedEditing,
                              multiTurnCompletion: multiTurnCompletion,
                              searchToResult: searchToResult,
                              weeklyReopened: weeklyReopened)
    }

    /// ISO 周：周一为一周起点、周四须在本周内（ISO 8601）。
    public static var isoCalendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "GMT") ?? .gmt
        calendar.firstWeekday = 2
        calendar.minimumDaysInFirstWeek = 4
        return calendar
    }

    private static func sessionKey(_ event: MetricEvent) -> String {
        if let session = event.sessionID { return session.uuidString }
        return event.id.uuidString
    }
}
