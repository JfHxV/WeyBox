import SwiftUI
import Combine

/// 最近的搜索记录：只存在本机（UserDefaults），默认保留 5 条，可在设置 › 搜索里改成 2 / 5 / 10 条，或逐条 / 一键清除。
final class SearchHistory: ObservableObject {
    static let shared = SearchHistory()
    static let keepOptions = [2, 5, 10]

    private static let itemsKey = "weybox.searchHistory"
    private static let limitKey = "weybox.searchKeep"

    @Published private(set) var items: [String]
    @Published private(set) var limit: Int

    private init() {
        let d = UserDefaults.standard
        let saved = d.integer(forKey: SearchHistory.limitKey)
        limit = SearchHistory.keepOptions.contains(saved) ? saved : 5
        items = (d.array(forKey: SearchHistory.itemsKey) as? [String]) ?? []
        trim()
    }

    /// 新记录放最前面；相同关键词只保留一条
    func add(_ term: String) {
        let t = term.trimmed
        guard !t.isEmpty else { return }
        items.removeAll { $0 == t }
        items.insert(t, at: 0)
        trim()
        save()
    }

    func remove(_ term: String) {
        items.removeAll { $0 == term }
        save()
    }

    func clear() {
        items = []
        save()
    }

    func setLimit(_ n: Int) {
        guard SearchHistory.keepOptions.contains(n) else { return }
        limit = n
        UserDefaults.standard.set(n, forKey: SearchHistory.limitKey)
        trim()
        save()
    }

    /// 清除全部本地数据时使用：记录和保留个数都恢复默认
    func reset() {
        items = []
        limit = 5
        UserDefaults.standard.removeObject(forKey: SearchHistory.itemsKey)
        UserDefaults.standard.removeObject(forKey: SearchHistory.limitKey)
    }

    private func trim() {
        if items.count > limit { items = Array(items.prefix(limit)) }
    }

    private func save() {
        UserDefaults.standard.set(items, forKey: SearchHistory.itemsKey)
    }
}
