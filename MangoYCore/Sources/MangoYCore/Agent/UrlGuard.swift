import Foundation

/// URL 外发前的本地预检（P2 §4.3）。
///
/// 为什么要它：URL 文本本身会发给 `api.deepseek.com` —— **一个内网地址就等于把内网拓扑送出去**，
/// 而 DeepSeek 那边根本抓不到它。所以是"常见的误输"护栏，不是防火墙。
public enum UrlGuard {
    public static let maxURLChars = 8192

    public static func validate(_ raw: String) throws -> URL {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw UrlGuardError.empty }
        guard trimmed.count <= maxURLChars else { throw UrlGuardError.tooLong(trimmed.count) }
        guard let parsed = URL(string: trimmed), let scheme = parsed.scheme?.lowercased() else {
            throw UrlGuardError.notAbsolute
        }
        guard scheme == "http" || scheme == "https" else { throw UrlGuardError.scheme(scheme) }
        guard let host = parsed.host, !host.isEmpty else { throw UrlGuardError.noHost }
        // URL 里的账密会跟着请求头一起落到日志里，且 DeepSeek 也不需要它们
        guard parsed.user == nil, parsed.password == nil else { throw UrlGuardError.credentials }
        guard !looksInternal(host) else { throw UrlGuardError.internalHost(host) }
        return parsed
    }

    /// 八类：`localhost`/`::1`/`0.0.0.0`、`.local`/`.internal`/`.lan`、`0.`、`10.`、`127.`、
    /// `169.254.`、`172.16–31.`、`192.168.`、`100.64–127.`（照 MangoX `looksInternal`）。
    ///
    /// P6.2：除了规范写法，还要挡住解析器会当成同一个内网地址的非规范写法——
    /// 简写 IPv4（`127.1`）、十进制/十六进制/八进制整数（`2130706433`、`0x7f.0.0.1`、`0177.0.0.1`）、
    /// IPv4 映射/链路本地 IPv6（`::ffff:127.0.0.1`、`fe80::1`）。IPv6 只放行全球单播（首段 2/3 开头）。
    public static func looksInternal(_ hostname: String) -> Bool {
        var host = hostname.lowercased()
        if host.hasPrefix("["), host.hasSuffix("]") { host = String(host.dropFirst().dropLast()) }
        while host.hasSuffix(".") { host.removeLast() }
        if host == "localhost" || host == "::1" || host == "::" || host == "0.0.0.0" { return true }
        if host.hasSuffix(".local") || host.hasSuffix(".internal") || host.hasSuffix(".lan") { return true }

        // IPv6：只认全球单播（2000::/3），其余（::、::1、fe80::、fc/fd::、ff0x::、::ffff:…）都算内网
        if host.contains(":") {
            let first = host.split(separator: ":", omittingEmptySubsequences: false).first.map(String.init) ?? ""
            return !(first.hasPrefix("2") || first.hasPrefix("3"))
        }

        let parts = host.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        guard let last = parts.last, !last.isEmpty else { return true }
        // 末段是纯数字 / 0x 开头 = 数字主机（IPv4 或其简写/进制变体）。
        // URL 解析器可能把 127.1、2130706433、0x7f.0.0.1 都解析成 IPv4——非规范四段十进制一律拒。
        let numericLast = last.allSatisfy { $0.isASCII && $0.isNumber } || last.hasPrefix("0x")
        guard numericLast else { return false }
        guard parts.count == 4,
              parts.allSatisfy({ part in
                  part.count <= 3 && !part.hasPrefix("0x")
                      && !(part.count > 1 && part.hasPrefix("0"))   // 0177 这类八进制写法
                      && part.allSatisfy { $0.isASCII && $0.isNumber }
                      && UInt8(part) != nil
              }),
              let a = Int(parts[0]), let b = Int(parts[1]) else { return true }
        if a == 0 || a == 10 || a == 127 { return true }
        if a == 169 && b == 254 { return true }
        if a == 172 && (16...31).contains(b) { return true }
        if a == 192 && b == 168 { return true }
        if a == 100 && (64...127).contains(b) { return true }
        return false
    }
}

public enum UrlGuardError: Error, Equatable, LocalizedError {
    case empty
    case tooLong(Int)
    case notAbsolute
    case scheme(String)
    case noHost
    case credentials
    case internalHost(String)

    /// 首句说事、第二句说下一步。**内网那条必须说清"为什么连不上也得拒"**。
    public var message: String {
        switch self {
        case .empty:
            return "没给网址。粘一个 http(s) 开头的公开页面地址。"
        case .tooLong(let count):
            return "网址 \(count) 个字符，超过 \(UrlGuard.maxURLChars) 的上限。多半是把正文一起粘进来了。"
        case .notAbsolute:
            return "这不是一个完整的网址。要 http:// 或 https:// 开头、带主机名的那种。"
        case .scheme(let scheme):
            return "只支持 http / https，拿到的是 \(scheme)。"
        case .noHost:
            return "网址里没有主机名。像 https://example.com/page 这样带上域名再试。"
        case .credentials:
            return "网址里带了用户名或密码，这类地址不外发 —— 换一个不带账密的链接。"
        case .internalHost(let host):
            return "内网地址不外发（\(host)）。网址本身会发给 api.deepseek.com，等于把内网拓扑送出去。"
        }
    }

    /// 界面只认 `errorDescription`，`.message` 不参与渲染
    public var errorDescription: String? { message }
}
