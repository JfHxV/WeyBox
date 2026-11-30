import Foundation
import CryptoKit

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
    private var writesSincePrune = 0
    private let pruneThreshold = 60_000_000      // 超过 60 MB 时，删掉最旧的文件，直到 40 MB 以内
    private let pruneTarget = 40_000_000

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
        try? data.write(to: fileURL(key, c), options: .atomic)
        writesSincePrune += 1
        if writesSincePrune >= 20 {
            writesSincePrune = 0
            pruneIfNeeded()
        }
    }

    func clear(_ c: ImageCategory) {
        try? fm.removeItem(at: folder(c))
    }

    func clearAll() {
        try? fm.removeItem(at: root)
    }

    func totalSize() -> Int {
        files(in: root).reduce(0) { $0 + $1.size }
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

    /// 总量超限时先删最旧的；当前用户自己的头像不参与清理
    private func pruneIfNeeded() {
        var all = files(in: root).filter { !$0.url.path.contains("/\(ImageCategory.userAvatar.rawValue)/") }
        var total = all.reduce(0) { $0 + $1.size }
        guard total > pruneThreshold else { return }
        all.sort { $0.date < $1.date }
        for f in all {
            if total <= pruneTarget { break }
            try? fm.removeItem(at: f.url)
            total -= f.size
        }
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

enum CacheManager {
    static let autoClearKey = "autoClearCache"
    static let prefetchKey = "prefetchPosts"

    /// 设置里的「自动清除缓存」，默认开启
    static var autoClearEnabled: Bool {
        UserDefaults.standard.object(forKey: autoClearKey) as? Bool ?? true
    }

    /// 全量刷新之后调用：「自动清除缓存」开启才会清除，关闭则什么都不做
    static func autoClearIfEnabled() async {
        guard autoClearEnabled else { return }
        await clearForRefresh()
    }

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
    }

    static func sizeText() async -> String {
        let bytes = await DiskImageCache.shared.totalSize()
        if bytes < 1024 { return "0 KB" }
        if bytes < 1_048_576 { return "\(bytes / 1024) KB" }
        return String(format: "%.1f MB", Double(bytes) / 1_048_576)
    }
}

/// 预获取：Feed 加载出新帖子后，在后台悄悄把前几篇的内容、前两张图、作者头像和第一页评论取回来，点开就是秒开。
/// 一次只取一篇，中间留间隔，避免请求太密集触发风控；遇到「需要登录」就立刻停止。
@MainActor
final class Prefetcher {
    static let shared = Prefetcher()
    private var queue: [HeyPost] = []
    private var requested = Set<String>()
    private var running = false

    static var enabled: Bool {
        UserDefaults.standard.object(forKey: CacheManager.prefetchKey) as? Bool ?? true
    }

    func enqueue(_ posts: [HeyPost], limit: Int = 4) {
        guard Prefetcher.enabled, NetworkMonitor.shared.isOnline else { return }
        for p in posts.prefix(limit)
        where ContentCache.shared.detail(for: p.linkId) == nil && requested.insert(p.linkId).inserted {
            queue.append(p)
        }
        guard !running, !queue.isEmpty else { return }
        running = true
        Task { await drain() }
    }

    /// 全量刷新时调用：旧的预获取任务作废
    func reset() {
        queue.removeAll()
        requested.removeAll()
    }

    private func drain() async {
        while !queue.isEmpty {
            let post = queue.removeFirst()
            do {
                let detail = try await WeyboxAPI.shared.fetchDetail(for: post)
                ContentCache.shared.setDetail(detail, for: post.linkId)

                if let avatar = detail.avatar ?? post.avatar {
                    await ImageLoader.shared.preload(avatar, maxPixels: 100, category: .avatar)
                }
                let imageURLs = detail.blocks.compactMap { b -> URL? in
                    if case .image(let u, false) = b.kind { return u } else { return nil }
                }
                for u in imageURLs.prefix(2) {
                    await ImageLoader.shared.preload(u, maxPixels: 700, category: .postImage)
                }
                if let comments = try? await WeyboxAPI.shared.fetchComments(linkId: post.linkId, page: 1) {
                    ContentCache.shared.setComments(comments, for: post.linkId)
                }
            } catch {
                if case APIError.needLogin = error { queue.removeAll() }   // 被要求验证：别再继续请求
            }
            try? await Task.sleep(nanoseconds: 800_000_000)
        }
        running = false
    }
}
