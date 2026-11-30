import Foundation
import Network
import Combine

/// 当前是否有网络（用 NWPathMonitor 监听）。
/// 没网时列表页会显示提示，常见原因：手表没连 Wi-Fi / iPhone，或系统里不允许本 App 使用网络。
final class NetworkMonitor: ObservableObject {
    static let shared = NetworkMonitor()

    @Published private(set) var isOnline = true
    private let monitor = NWPathMonitor()

    private init() {
        monitor.pathUpdateHandler = { [weak self] path in
            let online = path.status == .satisfied
            DispatchQueue.main.async { self?.isOnline = online }
        }
        monitor.start(queue: DispatchQueue(label: "weybox.netmonitor"))
    }
}

enum NetworkAccess {
    private static let primedKey = "weybox.networkPrimed"

    /// 首次启动时调用。
    /// watchOS / iOS 没有「申请网络权限」的 API：系统会在 App 第一次联网时，按需弹出网络 / 无线数据的授权提示。
    /// 所以这里在首次启动时主动联网一次，让提示在一开始出现，而不是等到用户第一次点开帖子。
    /// 请求只是对官方 API 主机的一个 HEAD，不带 Cookie，不含任何账号信息。
    static func primeIfNeeded() {
        let defaults = UserDefaults.standard
        guard !defaults.bool(forKey: primedKey) else { return }
        defaults.set(true, forKey: primedKey)

        Task.detached(priority: .utility) {
            guard let url = URL(string: "https://" + weyboxAPIHost + "/") else { return }
            var req = URLRequest(url: url, timeoutInterval: 15)
            req.httpMethod = "HEAD"
            _ = try? await URLSession.shared.data(for: req)
        }
    }
}
