import Foundation

/// 网络错误的翻译与重试。
/// 手表经 iPhone / 刚唤醒的 Wi-Fi 联网时，第一次请求常因连接还没准备好而失败，所以对「瞬时错误」做少量重试；
/// 报错时带上错误码和主机名，方便判断到底是哪一环（TLS、证书、DNS、超时……）出了问题。
enum NetworkDiagnostics {
    /// 把错误翻译成中文，并附上错误码 / 主机，TLS 类错误再给出排查提示
    nonisolated static func describe(_ error: Error) -> String {
        let ns = error as NSError
        guard ns.domain == NSURLErrorDomain else { return error.localizedDescription }

        let code = URLError.Code(rawValue: ns.code)
        let host = (ns.userInfo[NSURLErrorFailingURLErrorKey] as? URL)?.host
        let stream = (ns.userInfo["_kCFStreamErrorCodeKey"] as? NSNumber)?.intValue

        var isTLS = false
        var text: String
        switch code {
        case .secureConnectionFailed:
            text = "TLS 握手失败"
            isTLS = true
        case .serverCertificateUntrusted, .serverCertificateHasBadDate, .serverCertificateHasUnknownRoot,
             .serverCertificateNotYetValid, .clientCertificateRejected, .clientCertificateRequired:
            text = "服务器证书不被信任"
            isTLS = true
        case .appTransportSecurityRequiresSecureConnection:
            text = "不安全的连接被系统拦截"
        case .notConnectedToInternet:
            text = "手表当前没有网络"
        case .timedOut:
            text = "连接超时"
        case .networkConnectionLost:
            text = "网络连接中断"
        case .cannotFindHost, .dnsLookupFailed:
            text = "域名解析失败"
        case .cannotConnectToHost:
            text = "无法连接到服务器"
        default:
            text = ns.localizedDescription
        }

        var detail = "（\(ns.code)"
        if let stream, stream != 0 { detail += "/\(stream)" }
        detail += host.map { "，\($0)" } ?? ""
        detail += "）"

        let hint = isTLS
            ? "\n请检查：手表和 iPhone 的日期时间是否准确；是否开了会拦截 HTTPS 的 VPN / 代理 / 广告过滤；换一个网络再试。"
            : ""
        return text + detail + hint
    }

    /// 值得重试的瞬时错误
    static func isTransient(_ error: Error) -> Bool {
        guard let e = error as? URLError else { return false }
        switch e.code {
        case .secureConnectionFailed, .networkConnectionLost, .timedOut,
             .cannotConnectToHost, .dnsLookupFailed, .notConnectedToInternet:
            return true
        default:
            return false
        }
    }

    /// 带重试的下载（图片 / 表情用；API 请求有自己的重试逻辑）
    static func data(from url: URL, retries: Int = 1) async throws -> (Data, URLResponse) {
        var attempt = 0
        while true {
            do {
                return try await URLSession.shared.data(from: url)
            } catch {
                if attempt < retries, isTransient(error) {
                    attempt += 1
                    try await Task.sleep(nanoseconds: 800_000_000)
                    continue
                }
                throw error
            }
        }
    }
}
