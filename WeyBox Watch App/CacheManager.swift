import Foundation
import CryptoKit
import Combine

/// 浏览历史完全保存在本机，与服务器历史记录分开。
@MainActor
final class LocalHistoryStore: ObservableObject {
    static let shared = LocalHistoryStore()
    @Published private(set) var posts: [HeyPost] = []
    private let key = "weybox.localHistory.v1"
    private let limitKey = "weybox.localHistoryLimit"
    private let customLimitKey = "weybox.localHistoryCustomLimit"

    private init() { load() }

    var limit: Int {
        let n = UserDefaults.standard.integer(forKey: limitKey)
        if n == 50 || n == 100 { return n }
        return max(1, min(500, UserDefaults.standard.integer(forKey: customLimitKey) == 0 ? 50 : UserDefaults.standard.integer(forKey: customLimitKey)))
    }

    func setLimit(_ value: Int) {
        UserDefaults.standard.set(value, forKey: limitKey)
        posts = Array(posts.prefix(limit))
        save()
    }

    func setCustomLimit(_ value: Int) {
        UserDefaults.standard.set(0, forKey: limitKey)
        UserDefaults.standard.set(max(1, min(500, value)), forKey: customLimitKey)
        posts = Array(posts.prefix(limit))
        save()
    }

    func record(_ post: HeyPost) {
        posts.removeAll { $0.id == post.id }
        posts.insert(post, at: 0)
        posts = Array(posts.prefix(limit))
        save()
    }

    func clear() { posts = []; save() }

    private func load() {
        guard let data = UserDefaults.standard.data(forKey: key),
              let decoded = try? JSONDecoder().decode([HeyPost].self, from: data) else { return }
        posts = Array(decoded.prefix(limit))
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(posts) else { return }
        UserDefaults.standard.set(data, forKey: key)
    }
}

/// 本地缓存的图片分类。全量刷新后按这个顺序清除：帖子图片 → 作者头像 → 帖子内容 → 评论。
enum ImageCategory: String, CaseIterable {
    case postImage      // 帖子图片：列表预览、正文图片、游戏封面
    case avatar         // 作者头像：帖子作者、评论者、关注 / 粉丝、消息里的人
    case comment        // 评论里的图片（和评论一起，最后清除）
    case userAvatar     // 当前登录用户自己的头像 / 铭牌：全量刷新不会清除
}

/// 图片的磁盘缓存：存的是下载到的原始数据（已经是手表能解码的格式），下次直接读文件，不再联网。
actor DiskImageCache {
    static let shared = DiskImageCache()

    private let root: URL
    private let fm = FileManager.default
    private let maximumSize = 325 * 1_048_576
    private var knownSize: Int?

    init() {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        root = caches.appendingPathComponent("WeyBox", isDirectory: true)
    }

    private func folder(_ c: ImageCategory) -> URL {
        root.appendingPathComponent(c.rawValue, isDirectory: true)
    }

    private func fileURL(_ key: String, _ c: ImageCategory) -> URL {
        let digest = SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined()
        return folder(c).appendingPathComponent(digest)
    }

    func data(for key: String, in c: ImageCategory) -> Data? {
        let url = fileURL(key, c)
        guard let data = try? Data(contentsOf: url) else { return nil }
        try? fm.setAttributes([.modificationDate: Date()], ofItemAtPath: url.path)   // 最近用过：排到后面再被清理
        return data
    }

    func store(_ data: Data, key: String, in c: ImageCategory) {
        guard data.count <= 5_000_000 else { return }
        try? fm.createDirectory(at: folder(c), withIntermediateDirectories: true)
        let url = fileURL(key, c)
        let oldSize = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        guard (try? data.write(to: url, options: .atomic)) != nil else { return }
        knownSize = max(0, (knownSize ?? totalSize()) - oldSize + data.count)
        if knownSize! >= maximumSize { pruneIfNeeded() }
    }

    func clear(_ c: ImageCategory) {
        try? fm.removeItem(at: folder(c))
        knownSize = nil
    }

    func clearAll() {
        try? fm.removeItem(at: root)
        knownSize = 0
    }

    func totalSize() -> Int {
        let size = files(in: root).reduce(0) { $0 + $1.size }
        if size >= maximumSize {
            pruneIfNeeded()
            return knownSize ?? size
        }
        knownSize = size
        return size
    }

    // MARK: - 清理

    private func files(in dir: URL) -> [(url: URL, size: Int, date: Date)] {
        guard let e = fm.enumerator(at: dir, includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey]) else { return [] }
        var out: [(url: URL, size: Int, date: Date)] = []
        for case let url as URL in e {
            let v = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
            if let size = v?.fileSize { out.append((url: url, size: size, date: v?.contentModificationDate ?? .distantPast)) }
        }
        return out
    }

    /// 达到 325 MiB 上限时，按最近访问时间删除最旧缓存，直到回到上限内。
    private func pruneIfNeeded() {
        var all = files(in: root)
        var total = all.reduce(0) { $0 + $1.size }
        guard total >= maximumSize else { knownSize = total; return }
        all.sort { $0.date < $1.date }
        for f in all {
            if total < maximumSize { break }
            try? fm.removeItem(at: f.url)
            total -= f.size
        }
        knownSize = total
    }
}

/// 预获取到的帖子内容和评论（只放内存，用来让「点开帖子」立刻显示）
final class ContentCache {
    static let shared = ContentCache()
    private let lock = NSLock()
    private var details: [String: PostDetail] = [:]
    private var detailOrder: [String] = []
    private var commentPages: [String: [HeyComment]] = [:]
    private let limit = 30

    func detail(for id: String) -> PostDetail? {
        lock.lock(); defer { lock.unlock() }
        return details[id]
    }

    func setDetail(_ d: PostDetail, for id: String) {
        lock.lock(); defer { lock.unlock() }
        if details[id] == nil { detailOrder.append(id) }
        details[id] = d
        while detailOrder.count > limit {
            let old = detailOrder.removeFirst()
            details[old] = nil
            commentPages[old] = nil
        }
    }

    func comments(for id: String) -> [HeyComment]? {
        lock.lock(); defer { lock.unlock() }
        return commentPages[id]
    }

    func setComments(_ c: [HeyComment], for id: String) {
        lock.lock(); defer { lock.unlock() }
        commentPages[id] = c
    }

    func clearDetails() {
        lock.lock(); defer { lock.unlock() }
        details = [:]
        detailOrder = []
    }

    func clearComments() {
        lock.lock(); defer { lock.unlock() }
        commentPages = [:]
    }
}

/// Viewed game details are stored on disk so a previously opened game renders immediately offline.
actor GameInfoDiskCache {
    static let shared = GameInfoDiskCache()

    private struct Entry {
        let url: URL
        let modified: Date
        let size: Int
    }

    private let fileManager = FileManager.default
    private let directory: URL
    private let maximumEntries = 60
    private let maximumBytes = 20 * 1_048_576

    private init() {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first!
        directory = caches.appendingPathComponent("WeyBox/GameDetails", isDirectory: true)
    }

    func load(gameId: String, gameType: String?) -> GameInfo? {
        let url = fileURL(gameId: gameId, gameType: gameType)
        do {
            let data = try Data(contentsOf: url, options: [.mappedIfSafe])
            guard data.count <= 5_000_000 else {
                try? fileManager.removeItem(at: url)
                return nil
            }
            let info = try JSONDecoder().decode(GameInfo.self, from: data)
            try? fileManager.setAttributes([.modificationDate: Date()], ofItemAtPath: url.path)
            return info
        } catch {
            try? fileManager.removeItem(at: url)
            return nil
        }
    }

    func save(_ info: GameInfo, gameId: String, gameType: String?) {
        let url = fileURL(gameId: gameId, gameType: gameType)
        do {
            try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            let data = try encoder.encode(info)
            guard data.count <= 5_000_000 else { return }
            try data.write(to: url, options: .atomic)
            pruneIfNeeded()
        } catch {
            // Disk caching is best effort; the live game page remains usable.
        }
    }

    func clearAll() {
        try? fileManager.removeItem(at: directory)
    }

    func totalSize() -> Int {
        entries().reduce(0) { $0 + $1.size }
    }

    private func fileURL(gameId: String, gameType: String?) -> URL {
        let identity = "\(gameType?.lowercased() ?? "pc"):\(gameId)"
        let digest = SHA256.hash(data: Data(identity.utf8))
            .map { String(format: "%02x", $0) }.joined()
        return directory.appendingPathComponent(digest + ".json")
    }

    private func entries() -> [Entry] {
        guard let urls = try? fileManager.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else { return [] }
        return urls.compactMap { url in
            guard let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey]),
                  let size = values.fileSize else { return nil }
            return Entry(url: url, modified: values.contentModificationDate ?? .distantPast, size: size)
        }
    }

    private func pruneIfNeeded() {
        let oldestFirst = entries().sorted { $0.modified < $1.modified }
        var total = oldestFirst.reduce(0) { $0 + $1.size }
        var count = oldestFirst.count
        for entry in oldestFirst where count > maximumEntries || total > maximumBytes {
            try? fileManager.removeItem(at: entry.url)
            total -= entry.size
            count -= 1
        }
    }
}

enum CacheManager {
    /// 按优先顺序清除：帖子图片 → 作者头像 → 帖子内容 → 评论（含评论里的图片）。当前用户自己的头像不清除。
    static func clearForRefresh() async {
        await ImageLoader.shared.clear()
        await DiskImageCache.shared.clear(.postImage)
        await DiskImageCache.shared.clear(.avatar)
        ContentCache.shared.clearDetails()
        ContentCache.shared.clearComments()
        await DiskImageCache.shared.clear(.comment)
    }

    /// 设置里的「清除缓存」：全部清除（包括用户自己的头像）
    static func clearAll() async {
        URLCache.shared.removeAllCachedResponses()
        await ImageLoader.shared.clear()
        await EmojiStore.shared.clear()
        await DiskImageCache.shared.clearAll()
        ContentCache.shared.clearDetails()
        ContentCache.shared.clearComments()
        await GameInfoDiskCache.shared.clearAll()
    }

    static func sizeText() async -> String {
        let imageBytes = await DiskImageCache.shared.totalSize()
        let gameBytes = await GameInfoDiskCache.shared.totalSize()
        let bytes = imageBytes + gameBytes
        if bytes < 1024 { return "0 KB" }
        if bytes < 1_048_576 { return "\(bytes / 1024) KB" }
        return String(format: "%.1f MB", Double(bytes) / 1_048_576)
    }
}

/// 预获取：Feed 加载出新帖子后，在后台并行准备帖子内容、图片、作者头像和第一页评论。
/// 遇到「需要登录」就停止后续请求。
@MainActor
final class Prefetcher {
    static let shared = Prefetcher()
    private var queue: [HeyPost] = []
    private var requested = Set<String>()
    private var running = false
    private var generation = 0
    private var drainTask: Task<Void, Never>?

    func enqueue(_ posts: [HeyPost], limit: Int = 1) {
        guard NetworkMonitor.shared.isOnline else { return }
        // 当前任务之外最多排一个待预取帖子，避免快速翻页时堆积大量后台请求。
        let pendingLimit = running ? 1 : limit
        for p in posts.prefix(limit)
        where queue.count < pendingLimit
            && ContentCache.shared.detail(for: p.linkId) == nil
            && requested.insert(p.linkId).inserted {
            queue.append(p)
        }
        guard !running, !queue.isEmpty else { return }
        running = true
        let currentGeneration = generation
        drainTask = Task { await drain(generation: currentGeneration) }
    }

    /// 全量刷新时调用：旧的预获取任务作废
    func reset() {
        generation += 1
        queue.removeAll()
        requested.removeAll()
        drainTask?.cancel()
        drainTask = nil
        running = false
    }

    private func drain(generation currentGeneration: Int) async {
        while !queue.isEmpty, !Task.isCancelled, generation == currentGeneration {
            let post = queue.removeFirst()
            do {
                let detail = try await WeyboxAPI.shared.fetchDetail(for: post)
                ContentCache.shared.setDetail(detail, for: post.linkId)

                // 顺序请求，避免详情和评论同时发送；普通评论请求失败不影响正文和图片预取。
                do {
                    let comments = try await WeyboxAPI.shared.fetchComments(linkId: post.linkId, page: 1)
                    ContentCache.shared.setComments(comments, for: post.linkId)
                } catch let error as APIError {
                    switch error {
                    case .needLogin, .securityVerification:
                        queue.removeAll()
                        continue
                    default:
                        break
                    }
                } catch {
                    // 预取失败不阻断已成功获取的帖子详情和图片。
                }

                let imageURLs = detail.blocks.compactMap { b -> URL? in
                    if case .image(let u, false) = b.kind { return u } else { return nil }
                }
                await withTaskGroup(of: Void.self) { group in
                    if let avatar = detail.avatar ?? post.avatar {
                        group.addTask { await ImageLoader.shared.preload(avatar, maxPixels: 100, category: .avatar) }
                    }
                    for url in imageURLs.prefix(2) {
                        group.addTask { await ImageLoader.shared.preload(url, maxPixels: 700, category: .postImage) }
                    }
                }
            } catch {
                if case APIError.needLogin = error { queue.removeAll() }
                if case APIError.securityVerification = error { queue.removeAll() }
            }
        }
        if generation == currentGeneration {
            running = false
            drainTask = nil
        }
    }
}
