import Foundation

extension Notification.Name {
    static let weyboxEmojiCatalogDidSync = Notification.Name("weyboxEmojiCatalogDidSync")
}

/// 内置映射为离线兜底，并合并从小黑盒接口同步的最新表情。
enum EmojiCatalog {
    private static let lock = NSLock()
    private static var current: [String: String] = {
        guard let data = UserDefaults.standard.data(forKey: "weybox.syncedEmojiMap"),
              let saved = try? JSONDecoder().decode([String: String].self, from: data) else { return EmojiMap.urls }
        return EmojiMap.urls.merging(saved) { _, new in new }
    }()

    static var urls: [String: String] {
        lock.lock(); defer { lock.unlock() }
        return current
    }

    static func sync(_ incoming: [String: String]) {
        guard !incoming.isEmpty else { return }
        lock.lock()
        current.merge(incoming) { _, new in new }
        let snapshot = current
        lock.unlock()
        if let data = try? JSONEncoder().encode(snapshot) {
            UserDefaults.standard.set(data, forKey: "weybox.syncedEmojiMap")
        }
        NotificationCenter.default.post(name: .weyboxEmojiCatalogDidSync, object: nil)
    }

    static func url(for key: String) -> String? { urls[key] }
    static var builtInCount: Int { urls.count }
    static var extraCount: Int { max(0, urls.count - EmojiMap.urls.count) }
}
