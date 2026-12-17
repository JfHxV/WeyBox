import Foundation

enum AppInfo {
    static let contactEmail = "contact.jfx@icloud.com"
}

/// 错误展示。
/// - Debug 模式开启：显示详细原因（错误码、主机名、服务器返回的内容等）。
/// - Debug 模式关闭：只显示「xx出错」，并提示联系开发者。
enum ErrorText {
    static let debugKey = "debugMode"
    static var isDebug: Bool { UserDefaults.standard.bool(forKey: debugKey) }

    /// what：出错的动作，例如「加载帖子」「点赞」
    static func show(_ error: Error, _ what: String) -> String {
        // 「需要登录」这类用户自己就能处理的状态，不算故障，直接说明
        if let api = error as? APIError {
            switch api {
            case .needLogin, .securityVerification, .notLoggedIn, .contentUnavailable: return api.localizedDescription
            default: break
            }
        }
        if isDebug { return "\(what)失败：" + error.localizedDescription }
        return "\(what)出错，请联系开发者"
    }
}
