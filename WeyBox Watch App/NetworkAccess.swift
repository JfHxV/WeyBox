import Foundation
import Network
import Combine

/// 监听网络状态，让预取任务在离线时跳过网络请求。
final class NetworkMonitor: ObservableObject {
    static let shared = NetworkMonitor()

    @Published private(set) var isOnline = true
    private let monitor = NWPathMonitor()

    private init() {
        monitor.pathUpdateHandler = { [weak self] path in
            let online = path.status == .satisfied
            DispatchQueue.main.async {
                self?.isOnline = online
                if !online { Task { await self?.requestAccessIfNeeded() } }
            }
        }
        monitor.start(queue: DispatchQueue(label: "weybox.netmonitor"))
    }

    private var requesting = false

    /// 检测网络权限：路径不可用时，发起一次轻量的系统联网请求，
    /// 让系统弹出“允许联网 / 无线数据”的授权提示（watchOS 没有单独的授权 API，授权由系统在首次联网时请求）。
    func requestAccessIfNeeded() async {
        guard !requesting, let url = URL(string: "https://\(weyboxAPIHost)/") else { return }
        requesting = true
        defer { requesting = false }
        var request = URLRequest(url: url, timeoutInterval: 8)
        request.httpMethod = "HEAD"
        let config = URLSessionConfiguration.ephemeral
        config.waitsForConnectivity = false
        config.allowsCellularAccess = true
        config.allowsExpensiveNetworkAccess = true
        config.allowsConstrainedNetworkAccess = true
        _ = try? await URLSession(configuration: config).data(for: request)
    }
}
