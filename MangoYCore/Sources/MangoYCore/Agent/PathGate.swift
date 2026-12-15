import Foundation

/// 访问闸的拒绝原因（P2a §4 / §9 第 8 条）。
public enum PathGateError: Error, Hashable, Sendable, LocalizedError {
    case outsideRoot(String)
    case sensitivePath(String)
    case notText(String)
    case tooLarge(String, bytes: Int, limit: Int)
    case notFound(String)

    public var code: ToolErrorCode {
        switch self {
        case .outsideRoot: return .outsideRoot
        case .sensitivePath: return .sensitivePath
        case .notText: return .notText
        case .tooLarge: return .tooLarge
        case .notFound: return .notFound
        }
    }

    public var errorDescription: String? {
        switch self {
        case .outsideRoot(let path):
            return "`\(path)` 不在这次授权的位置里（只能读用户给过的位置或其子目录）"
        case .sensitivePath(let path):
            return "`\(path)` 是敏感文件，不读"
        case .notText(let path):
            return "`\(path)` 不是文本（二进制或非 UTF-8）"
        case .tooLarge(let path, let bytes, let limit):
            return "`\(path)` \(bytes) 字节，超过单文件上限 \(limit) 字节"
        case .notFound(let path):
            return "找不到 `\(path)`"
        }
    }
}

/// 访问边界的三道闸（P2a §4）：**授权根 / 符号链接 / 敏感文件**。
///
/// 这比"再加一个工具"重要得多：「分析一下这个目录」若没有闸，
/// 会把 `.ssh` 里的私钥当正文发给 DeepSeek。
public struct PathGate: Sendable {
    /// 被一律禁止当授权根的位置（§4 表）
    public static let forbiddenRoots: Set<String> = [
        "/", "/System", "/Library", "/Applications", "/usr", "/bin", "/sbin", "/private", "/var",
    ]

    public var roots: [URL]
    public var home: URL
    public var maxFileBytes: Int

    public init(roots: [URL], home: URL = URL(fileURLWithPath: NSHomeDirectory()), maxFileBytes: Int = 1_048_576) {
        self.home = home
        self.roots = roots
            .map { $0.standardizedFileURL }
            .filter { PathGate.isAllowedRoot($0, home: home) }
        self.maxFileBytes = maxFileBytes
    }

    // MARK: 路径

    /// 相对路径以 `~` 为默认根解析（§11 拍板），`~` 展开，不做任何存在性判断。
    public func expand(_ raw: String) -> URL {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("~") {
            return URL(fileURLWithPath: (trimmed as NSString).expandingTildeInPath).standardizedFileURL
        }
        if trimmed.hasPrefix("/") {
            return URL(fileURLWithPath: trimmed).standardizedFileURL
        }
        return home.appendingPathComponent(trimmed).standardizedFileURL
    }

    /// 三道闸 + 存在性。返回**解析掉符号链接之后**的真实路径（后续读的就是它）。
    public func resolve(_ raw: String) throws -> URL {
        let target = expand(raw)
        let manager = FileManager.default
        guard manager.fileExists(atPath: target.path) else {
            throw PathGateError.notFound(target.path)
        }
        let real = target.resolvingSymlinksInPath()
        // 闸 2：解析后的真实路径必须仍在授权根内（防 link -> /etc 逃逸）
        let rootsResolved = roots.map { $0.resolvingSymlinksInPath() }
        guard rootsResolved.contains(where: { PathGate.isInside(real, root: $0) }) else {
            throw PathGateError.outsideRoot(real.path)
        }
        // 闸 3：敏感文件黑名单
        guard !PathGate.isSensitive(real) else {
            throw PathGateError.sensitivePath(real.path)
        }
        // 被禁止的根即使混进了 roots 也要拦
        guard PathGate.isAllowedRoot(real, home: home) else {
            throw PathGateError.outsideRoot(real.path)
        }
        return real
    }

    public static func isAllowedRoot(_ url: URL, home: URL) -> Bool {
        let path = url.standardizedFileURL.path
        if forbiddenRoots.contains(path) { return false }
        if path == home.path || path == home.standardizedFileURL.path { return false }
        if path.hasPrefix(home.path + "/Library") { return false }
        return true
    }

    public static func isInside(_ url: URL, root: URL) -> Bool {
        let child = url.standardizedFileURL.path
        let base = root.standardizedFileURL.path
        return child == base || child.hasPrefix(base + "/")
    }

    /// 敏感文件黑名单（§4 表）。
    public static func isSensitive(_ url: URL) -> Bool {
        let name = url.lastPathComponent.lowercased()
        let path = url.path
        if name == ".netrc" { return true }
        if name.hasPrefix(".env") { return true }
        if name.hasPrefix("id_rsa") { return true }
        if name.hasPrefix("credentials") { return true }
        if [".pem", ".key", ".p12", ".kdbx"].contains(url.pathExtension.lowercased()) { return true }
        if url.pathComponents.contains(".ssh") { return true }
        if path.hasSuffix("/.git/config") || path == ".git/config" { return true }
        return false
    }
}
