import Foundation

/// 本地文件工具（P2a §4）：`read` / `ls` / `grep` —— **没有 bash**。
///
/// 任意命令就是任意副作用，而且没法逐条验证；读文件的三件套覆盖了 95% 的"看文件"需求。
public struct LocalTools: Sendable {
    public var gate: PathGate
    public var maxReadLines: Int
    public var maxLsEntries: Int
    public var maxGrepFiles: Int
    public var maxGrepBytes: Int
    public var maxGrepHits: Int
    public var grepSeconds: TimeInterval

    public init(gate: PathGate,
                maxReadLines: Int = 400,
                maxLsEntries: Int = 500,
                maxGrepFiles: Int = 200,
                maxGrepBytes: Int = 5 * 1024 * 1024,
                maxGrepHits: Int = 50,
                grepSeconds: TimeInterval = 15) {
        self.gate = gate
        self.maxReadLines = maxReadLines
        self.maxLsEntries = maxLsEntries
        self.maxGrepFiles = maxGrepFiles
        self.maxGrepBytes = maxGrepBytes
        self.maxGrepHits = maxGrepHits
        self.grepSeconds = grepSeconds
    }

    // MARK: - read

    /// 默认前 400 行；回报总行数与「还有 N 行」。超 1MB / 二进制 / 非 UTF-8 都拒。
    public func read(path: String, offset: Int? = nil, limit: Int? = nil) throws -> String {
        let url = try resolveWrapped(path)
        let values = try? url.resourceValues(forKeys: [.fileSizeKey, .isDirectoryKey])
        if values?.isDirectory == true {
            throw ToolFailure(code: .wrongType, message: "`\(rawName(path))` 是目录，不是文件",
                              hint: "要看目录内容用 ls")
        }
        if let size = values?.fileSize, size > gate.maxFileBytes {
            throw ToolFailure(code: .tooLarge, message: "`\(url.lastPathComponent)` \(size) 字节，超过单文件上限 \(gate.maxFileBytes)",
                              hint: "这个文件太大，让它截短、或换一个文件")
        }
        guard let data = try? Data(contentsOf: url) else {
            throw ToolFailure(code: .notFound, message: "读不到 `\(url.path)`", hint: nil)
        }
        let text = try decodeText(data, path: url.path)

        let lines = text.components(separatedBy: "\n")
        let total = lines.count
        let start = max(offset ?? 1, 1)
        let count = min(limit ?? maxReadLines, maxReadLines)
        guard start <= total else {
            return "\(url.path)\n共 \(total) 行；offset=\(start) 已越界"
        }
        let end = min(start + count - 1, total)
        var out = ["\(url.path)", "共 \(total) 行 · 显示 \(start)–\(end)"]
        for number in start...end {
            out.append("\(number): \(lines[number - 1])")
        }
        if end < total {
            out.append("还有 \(total - end) 行（用 offset=\(end + 1) 接着读）")
        }
        return out.joined(separator: "\n")
    }

    // MARK: - ls

    /// 只列一层；≤500 条；只回名字/类型/大小，不递归。
    public func ls(path: String, pattern: String? = nil) throws -> String {
        let url = try resolveWrapped(path)
        let manager = FileManager.default
        var isDirectory: ObjCBool = false
        guard manager.fileExists(atPath: url.path, isDirectory: &isDirectory) else {
            throw ToolFailure(code: .notFound, message: "找不到 `\(url.path)`", hint: nil)
        }
        if !isDirectory.boolValue {
            return "\(url.path) 是文件，不是目录\n- \(url.lastPathComponent) (file, \(sizeText(url)))"
        }
        let names = (try? manager.contentsOfDirectory(atPath: url.path)) ?? []
        let filtered = names.filter { matches(pattern, name: $0) }.sorted()
        let shown = filtered.prefix(maxLsEntries)
        var out = ["\(url.path)（\(filtered.count) 项" + (filtered.count > maxLsEntries ? "，只列前 \(maxLsEntries)" : "") + "）"]
        for name in shown {
            let child = url.appendingPathComponent(name)
            var childIsDirectory: ObjCBool = false
            manager.fileExists(atPath: child.path, isDirectory: &childIsDirectory)
            out.append(childIsDirectory.boolValue ? "- \(name)/ (dir)" : "- \(name) (file, \(sizeText(child)))")
        }
        if filtered.isEmpty { out.append("（空）") }
        return out.joined(separator: "\n")
    }

    // MARK: - grep

    /// 授权根内、只 `.md/.txt`、≤200 文件 / 5MB、命中 ≤50、15s 上限。
    public func grep(path: String, pattern: String, ignoreCase: Bool = false, maxResults: Int? = nil) throws -> String {
        let url = try resolveWrapped(path)
        let manager = FileManager.default
        var isDirectory: ObjCBool = false
        manager.fileExists(atPath: url.path, isDirectory: &isDirectory)

        var files: [URL] = []
        if isDirectory.boolValue {
            let keys: [URLResourceKey] = [.isRegularFileKey]
            if let enumerator = manager.enumerator(at: url, includingPropertiesForKeys: keys,
                                                   options: [.skipsHiddenFiles]) {
                for case let candidate as URL in enumerator {
                    if files.count >= maxGrepFiles { break }
                    guard isTextCandidate(candidate) else { continue }
                    files.append(candidate)
                }
            }
        } else {
            guard isTextCandidate(url) else {
                throw ToolFailure(code: .notText, message: "`\(url.lastPathComponent)` 不是 .md/.txt",
                                  hint: "grep 只扫 .md/.txt；别的文件用 read")
            }
            files = [url]
        }
        files.sort { $0.path < $1.path }

        let options: String.CompareOptions = ignoreCase ? [.caseInsensitive] : []
        let hitsLimit = min(maxResults ?? maxGrepHits, maxGrepHits)
        let started = Date()
        var bytes = 0
        var hits: [String] = []
        var scanned = 0
        var stopped = false
        var hitFiles = 0

        for file in files {
            if Date().timeIntervalSince(started) > grepSeconds { stopped = true; break }
            let size = (try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            if bytes + size > maxGrepBytes { stopped = true; break }
            guard let data = try? Data(contentsOf: file), let text = String(data: data, encoding: .utf8) else { continue }
            bytes += size
            scanned += 1
            var fileHadHit = false
            for (index, line) in text.components(separatedBy: "\n").enumerated() {
                guard line.range(of: pattern, options: options) != nil else { continue }
                hits.append("\(relative(file, to: url)):\(index + 1): \(line.trimmingCharacters(in: .whitespaces))")
                fileHadHit = true
                if hits.count >= hitsLimit { stopped = true; break }
            }
            if fileHadHit { hitFiles += 1 }
            if stopped { break }
        }

        var out = ["\(url.path)", "命中 \(hits.count) 处 · \(hitFiles) 个文件 · 扫了 \(scanned) 个文件"]
        if hits.isEmpty {
            out.append("（没有命中：换个更短的关键词，去掉正则符号）")
        } else {
            out.append(contentsOf: hits)
        }
        if stopped { out.append("（到上限了：命中数 / 文件数 / 字节数 / \(Int(grepSeconds))s 任一触顶就停）") }
        return out.joined(separator: "\n")
    }

    // MARK: - 工具

    private func resolveWrapped(_ path: String) throws -> URL {
        do {
            return try gate.resolve(path)
        } catch let error as PathGateError {
            throw ToolFailure(code: error.code,
                              message: error.errorDescription ?? "路径不可读",
                              hint: hint(for: error))
        }
    }

    private func hint(for error: PathGateError) -> String {
        switch error {
        case .outsideRoot:
            return "只能读用户给过的位置或其子目录；不要换写法重试，直接 ask 或 done 说明"
        case .sensitivePath:
            return "敏感文件不读，换写法也不行"
        case .notText:
            return "不是文本文件，读不了"
        case .tooLarge:
            return "文件超过 1MB，让用户截短或换文件"
        case .notFound:
            return "核对路径；不确定就 ask"
        }
    }

    private func decodeText(_ data: Data, path: String) throws -> String {
        if data.contains(0) {
            throw ToolFailure(code: .notText, message: "`\(path)` 含 NUL 字节，是二进制文件", hint: "不是文本，读不了")
        }
        guard let text = String(data: data, encoding: .utf8) else {
            throw ToolFailure(code: .notText, message: "`\(path)` 不是 UTF-8 文本", hint: "另存成 UTF-8 再读")
        }
        return text
    }

    private func rawName(_ path: String) -> String {
        gate.expand(path).lastPathComponent
    }

    private func matches(_ pattern: String?, name: String) -> Bool {
        guard let pattern, !pattern.isEmpty else { return true }
        if pattern.contains("*") || pattern.contains("?") {
            return fnmatch(pattern, name, FNM_CASEFOLD) == 0
        }
        return name.localizedCaseInsensitiveContains(pattern)
    }

    private func isTextCandidate(_ url: URL) -> Bool {
        ["md", "markdown", "txt"].contains(url.pathExtension.lowercased())
    }

    private func relative(_ file: URL, to base: URL) -> String {
        if file.path.hasPrefix(base.path + "/") {
            return String(file.path.dropFirst(base.path.count + 1))
        }
        return file.lastPathComponent
    }

    private func sizeText(_ url: URL) -> String {
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        if size < 1024 { return "\(size) B" }
        if size < 1024 * 1024 { return String(format: "%.1f KB", Double(size) / 1024) }
        return String(format: "%.1f MB", Double(size) / 1024 / 1024)
    }
}
