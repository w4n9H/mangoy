#if DEBUG
import AppKit
import Foundation
import QuartzCore
import SwiftUI

/// P6.2 性能走查口子（仅 DEBUG）：耗时写独立 perf.log，绝不写画布事件流。
///
/// 打开方式：
/// - `MANGOY_PERF_LIB=1` 铺 20 画布 / 200 块基准库（只在空库上铺一次）
/// - `MANGOY_PERF_LOG=/tmp/mangoy-perf.log` 写日志（缺省也是这个路径）
/// - `MANGOY_PERF_MODE=pan|zoom` 启动后自动驱动 5 秒合成平移 / 缩放并统计帧率
/// - `MANGOY_PERF_SEARCH=1` 自动输入 5 个词并记录搜索刷新耗时
/// - `MANGOY_MODE=graph` 记录图谱快照 + 布局耗时
enum PerfProbe {
    static let launchedAt = CFAbsoluteTimeGetCurrent()

    static var isEnabled: Bool {
        let env = ProcessInfo.processInfo.environment
        return env["MANGOY_PERF_LOG"] != nil
            || env["MANGOY_PERF_LIB"] == "1"
            || env["MANGOY_PERF_MODE"] != nil
            || env["MANGOY_PERF_SEARCH"] == "1"
    }

    private static var logURL: URL {
        if let raw = ProcessInfo.processInfo.environment["MANGOY_PERF_LOG"], !raw.isEmpty {
            return URL(fileURLWithPath: raw)
        }
        return URL(fileURLWithPath: "/tmp/mangoy-perf.log")
    }

    private static let logLock = NSLock()
    private static let frameLock = NSLock()
    private static var frameStamps: [CFTimeInterval] = []
    private static var driveStart: CFTimeInterval?
    private static var driver: ((Double) -> Void)?

    static func mark(_ event: String, _ detail: String = "") {
        guard isEnabled else { return }
        let elapsed = (CFAbsoluteTimeGetCurrent() - launchedAt) * 1000
        let line = String(format: "+%.0fms %@%@\n", elapsed, event, detail.isEmpty ? "" : " " + detail)
        logLock.lock()
        defer { logLock.unlock() }
        let url = logURL
        if let data = line.data(using: .utf8) {
            if let handle = try? FileHandle(forWritingTo: url) {
                handle.seekToEndOfFile()
                handle.write(data)
                try? handle.close()
            } else {
                try? data.write(to: url, options: .atomic)
            }
        }
    }

    static func time<T>(_ label: String, _ detail: @autoclosure () -> String = "", _ body: () -> T) -> T {
        guard isEnabled else { return body() }
        let start = CFAbsoluteTimeGetCurrent()
        let result = body()
        let ms = (CFAbsoluteTimeGetCurrent() - start) * 1000
        mark(label, String(format: "ms=%.2f %@", ms, detail()))
        return result
    }

    static func beginFrames() {
        frameLock.lock()
        frameStamps.removeAll()
        driveStart = nil
        driver = nil
        frameLock.unlock()
    }

    /// 由显示链接每帧回调驱动走查动作（`body` 收到距首帧的秒数）。
    static func beginDrive(_ body: @escaping (Double) -> Void) {
        frameLock.lock()
        frameStamps.removeAll()
        driveStart = nil
        driver = body
        frameLock.unlock()
    }

    static func stopDrive() {
        frameLock.lock()
        driver = nil
        frameLock.unlock()
    }

    static func recordFrame(_ stamp: CFTimeInterval) {
        guard isEnabled else { return }
        frameLock.lock()
        frameStamps.append(stamp)
        if driveStart == nil { driveStart = stamp }
        let elapsed = stamp - (driveStart ?? stamp)
        let active = driver
        frameLock.unlock()
        active?(elapsed)
    }

    static func endFrames(_ label: String, _ detail: String = "") {
        guard isEnabled else { return }
        frameLock.lock()
        let stamps = frameStamps
        frameStamps.removeAll()
        frameLock.unlock()
        guard stamps.count > 1 else {
            mark(label, detail.isEmpty ? "frames=0" : "frames=0 " + detail)
            return
        }
        var intervals: [Double] = []
        var maxGap = 0.0
        for index in 1..<stamps.count {
            let gap = (stamps[index] - stamps[index - 1]) * 1000
            intervals.append(gap)
            maxGap = max(maxGap, gap)
        }
        let total = stamps[stamps.count - 1] - stamps[0]
        let fps = total > 0 ? Double(stamps.count - 1) / total : 0
        let over33 = intervals.filter { $0 > 33.33 }.count
        let pct = intervals.isEmpty ? 0 : Double(over33) / Double(intervals.count) * 100
        let suffix = detail.isEmpty ? "" : " " + detail
        mark(label, String(format: "frames=%d avgFPS=%.1f >33ms=%.1f%% maxGap=%.1fms", stamps.count, fps, pct, maxGap) + suffix)
    }
}

/// 挂在画布上的显示链接探针：只统计真实出帧间隔，不参与布局与命中。
struct PerfFrameProbe: NSViewRepresentable {
    final class ProbeView: NSView {
        private var link: CADisplayLink?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            link?.invalidate()
            link = nil
            guard PerfProbe.isEnabled, window != nil else { return }
            let next = displayLink(target: self, selector: #selector(tick(_:)))
            next.add(to: .main, forMode: .common)
            link = next
        }

        @objc private func tick(_ sender: CADisplayLink) {
            PerfProbe.recordFrame(CACurrentMediaTime())
        }

        deinit { link?.invalidate() }
    }

    func makeNSView(context: Context) -> NSView { ProbeView() }
    func updateNSView(_ nsView: NSView, context: Context) {}
}
#endif
