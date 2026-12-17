import Foundation
import Combine

/// 当前公网 IP：只在「个人信息」页显示用，向第三方 IP 查询服务（api.ipify.org）请求一次，不保存、不上传到别处。
enum PublicIP {
    static func fetch() async -> String? {
        guard let url = URL(string: "https://api.ipify.org?format=text") else { return nil }
        var req = URLRequest(url: url, timeoutInterval: 8)
        req.cachePolicy = .reloadIgnoringLocalCacheData
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              (resp as? HTTPURLResponse)?.statusCode == 200,
              let text = String(data: data, encoding: .utf8)?.trimmed,
              text.count <= 45,
              text.range(of: "^[0-9a-fA-F:.]+$", options: .regularExpression) != nil else { return nil }
        return text
    }
}

/// 内存里的当前 IP（每次启动重新查询，不落盘）
final class IPStore: ObservableObject {
    static let shared = IPStore()
    @Published private(set) var ip: String?
    @Published private(set) var isLoading = false

    private init() {}

    @MainActor
    func refresh() async {
        guard !isLoading else { return }
        isLoading = true
        defer { isLoading = false }
        ip = await PublicIP.fetch()
    }
}
