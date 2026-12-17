import Foundation

/// 画布事件流的磁盘形态：`<root>/canvases/<canvasUUID>/events.jsonl`（D1 的唯一真相）。
///
/// 三条硬规矩：
/// 1. **append-only**：只往文件尾追加，永不改写、永不删行（撤销也是追加）；
/// 2. **一批一次 write**：一个 ChangeSet 的多行拼成一次 `write(2)`，减少崩溃时留下半行；
/// 3. **读不抛**：坏行（半行 / 手改坏了）跳过并计数，绝不因为一行坏掉就丢掉整张画布。
public struct EventLog: Sendable {
    public let root: URL

    public init(root: URL) {
        self.root = root
    }

    /// 默认根目录 `~/.mangoy`。Debug 包（bundle id `moofs.mangoy.dev`，与正式包隔离）
    /// 落 `~/.mangoy-dev` —— 开发/走查直接启动也不会碰用户的正式库。
    public static var defaultRoot: URL {
        let home = FileManager.default.homeDirectoryForCurrentUser
        #if DEBUG
        if Bundle.main.bundleIdentifier == "moofs.mangoy.dev" {
            return home.appendingPathComponent(".mangoy-dev", isDirectory: true)
        }
        #endif
        return home.appendingPathComponent(".mangoy", isDirectory: true)
    }

    public func canvasDirectory(_ canvasID: CanvasID) -> URL {
        root.appendingPathComponent("canvases", isDirectory: true)
            .appendingPathComponent(canvasID.raw.uuidString, isDirectory: true)
    }

    public func fileURL(_ canvasID: CanvasID) -> URL {
        canvasDirectory(canvasID).appendingPathComponent("events.jsonl")
    }

    // MARK: - 写

    /// 追加一批事件。整个 ChangeSet 拼成一次 write，避免逐行写出的半行。
    public func append(_ events: [Event], canvas canvasID: CanvasID) throws {
        guard !events.isEmpty else { return }
        let directory = canvasDirectory(canvasID)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        var payload = Data()
        let encoder = EventCodec.makeEncoder()
        for event in events {
            payload.append(try encoder.encode(event))
            payload.append(0x0A) // \n
        }

        let path = fileURL(canvasID).path
        // O_RDWR 而不是 O_WRONLY：要 pread 看上一批的最后一字节（见下面补换行）
        let fd = open(path, O_RDWR | O_APPEND | O_CREAT, 0o644)
        guard fd >= 0 else { throw LogError.openFailed(path: path, code: errno) }
        defer { close(fd) }

        // 上次崩在半个 JSON 上时文件末尾没有换行——直接追加会把新事件粘在坏行后面，
        // "一条坏行"就变成"两条坏事"。先补一个 \n 把坏行封口，坏行照旧只被跳过。
        if endsWithoutNewline(fd: fd) {
            payload.insert(0x0A, at: 0)
        }

        var written = 0
        while written < payload.count {
            let n = payload.withUnsafeBytes { buffer -> Int in
                guard let base = buffer.baseAddress else { return -1 }
                return write(fd, base.advanced(by: written), payload.count - written)
            }
            if n <= 0 { throw LogError.writeFailed(path: path, code: errno) }
            written += n
        }
    }

    /// 文件末尾不是 \n（或被截断在半个 JSON 上）就返回 true。
    private func endsWithoutNewline(fd: Int32) -> Bool {
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_size > 0 else { return false }
        var last: UInt8 = 0
        return pread(fd, &last, 1, info.st_size - 1) == 1 && last != 0x0A
    }

    // MARK: - 读
    public struct ReadResult: Sendable {
        public var events: [Event]
        /// 解析不了的行（崩溃留下的半行、手改坏的）——只跳过，不中断
        public var skippedLines: Int
        public var lastSeq: Int { events.last?.seq ?? 0 }
    }

    public func read(_ canvasID: CanvasID) throws -> ReadResult {
        let path = fileURL(canvasID)
        guard let data = try? Data(contentsOf: path) else {
            return ReadResult(events: [], skippedLines: 0)
        }
        let decoder = EventCodec.makeDecoder()
        var events: [Event] = []
        var skipped = 0
        for line in data.split(separator: 0x0A, omittingEmptySubsequences: true) {
            if let event = try? decoder.decode(Event.self, from: Data(line)) {
                events.append(event)
            } else {
                skipped += 1
            }
        }
        return ReadResult(events: events, skippedLines: skipped)
    }

    /// 扫 `canvases/*/events.jsonl`；目录名不是合法 UUID 的忽略（不是我们建的）。
    public func canvasIDs() throws -> [CanvasID] {
        let directory = root.appendingPathComponent("canvases", isDirectory: true)
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: directory.path) else { return [] }
        return names.compactMap { name -> CanvasID? in
            guard let uuid = UUID(uuidString: name) else { return nil }
            let id = CanvasID(raw: uuid)
            return FileManager.default.fileExists(atPath: fileURL(id).path) ? id : nil
        }
    }

    // MARK: - 删 / 挪

    public func remove(_ canvasID: CanvasID) throws {
        let directory = canvasDirectory(canvasID)
        guard FileManager.default.fileExists(atPath: directory.path) else { return }
        try FileManager.default.removeItem(at: directory)
    }

    /// 坏到没法用的事件流不删，挪进 `quarantine/` 留证据。
    @discardableResult
    public func quarantine(_ canvasID: CanvasID, reason: String) throws -> URL {
        let source = fileURL(canvasID)
        let stamp = Int(Date().timeIntervalSince1970)
        let destination = root.appendingPathComponent("quarantine", isDirectory: true)
            .appendingPathComponent("\(canvasID.raw.uuidString)-\(stamp)-\(reason).jsonl")
        try FileManager.default.createDirectory(
            at: destination.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try FileManager.default.moveItem(at: source, to: destination)
        return destination
    }
}

public enum LogError: Error, CustomStringConvertible, Equatable {
    case openFailed(path: String, code: Int32)
    case writeFailed(path: String, code: Int32)

    public var description: String {
        switch self {
        case .openFailed(let path, let code): return "打不开事件流 \(path)（errno \(code)）"
        case .writeFailed(let path, let code): return "写入事件流失败 \(path)（errno \(code)）"
        }
    }
}
