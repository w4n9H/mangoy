import Foundation

/// 把底层错误翻成一句人话（P2 §6.1「网络不通 · 检查网络/代理」）。
///
/// 为什么不直接 `error.localizedDescription`：那是英文（"The request timed out."），
/// 而且看不出该查什么；`URLError` 的 code 恰恰分得很细，能直接说成"没连上网""TLS 握手失败"。
public enum NetworkReason {

    public static func describe(_ error: Error) -> String {
        guard let urlError = error as? URLError else {
            let text = (error as NSError).localizedDescription
            return text.isEmpty ? "\(error)" : text
        }
        switch urlError.code {
        case .timedOut:
            return "超时（请求 20 秒没有响应）"
        case .notConnectedToInternet:
            return "这台机器没连上网"
        case .networkConnectionLost:
            return "连接中途断了"
        case .cannotFindHost:
            return "域名解析不了（DNS）"
        case .cannotConnectToHost:
            return "连不上服务器（端口不通，或被代理拦了）"
        case .secureConnectionFailed, .serverCertificateUntrusted,
             .serverCertificateHasBadDate, .serverCertificateNotYetValid,
             .serverCertificateHasUnknownRoot:
            return "TLS 握手失败（多半是代理/公司网在中间拆包）"
        case .dataNotAllowed, .internationalRoamingOff:
            return "系统限制了这次联网（蜂窝数据/漫游）"
        default:
            let text = urlError.localizedDescription
            return text.isEmpty ? "网络错误（\(urlError.code.rawValue)）" : text
        }
    }

    /// 取消不是失败：URLSession 在 `Task.cancel()` 下抛 `URLError(.cancelled)`，
    /// 这条要还原成 `CancellationError`，别让它变成一条「网络不通」。
    public static func isCancellation(_ error: Error) -> Bool {
        if error is CancellationError { return true }
        if let urlError = error as? URLError, urlError.code == .cancelled { return true }
        return Task.isCancelled
    }
}
