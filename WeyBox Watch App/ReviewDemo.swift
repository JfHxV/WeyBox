import SwiftUI
import Combine
import UIKit

/// App Review 演示数据和互动。演示互动完全本地运行，不调用任何写接口。
@MainActor
final class ReviewDemoStore: ObservableObject {
    static let shared = ReviewDemoStore()
    static let demoUserID = "review-demo-user"

    private struct Snapshot: Codable {
        var likedPostIDs: Set<String> = []
        var favouritePostIDs: [String] = []
        var followedUserIDs: [String] = []
        var commentsByPost: [String: [HeyComment]] = [:]
        var likedCommentIDs: Set<String> = []
        var reportedIDs: Set<String>? = nil
    }

    @Published private(set) var isEnabled: Bool
    @Published private(set) var revision = 0

    private let enabledKey = "weybox.reviewDemo.enabled"
    private let snapshotKey = "weybox.reviewDemo.snapshot.v1"
    private var snapshot: Snapshot

    private init() {
        let defaults = UserDefaults.standard
        isEnabled = defaults.bool(forKey: enabledKey)
        if let data = defaults.data(forKey: snapshotKey),
           let decoded = try? JSONDecoder().decode(Snapshot.self, from: data) {
            snapshot = decoded
        } else {
            snapshot = Snapshot()
        }
    }

    func setEnabled(_ enabled: Bool) {
        guard isEnabled != enabled else { return }
        isEnabled = enabled
        UserDefaults.standard.set(enabled, forKey: enabledKey)
        if enabled {
            snapshot = Snapshot(favouritePostIDs: [Self.samplePosts[0].linkId],
                                followedUserIDs: ["demo-author-nova"])
        } else {
            snapshot = Snapshot()
            clearCommentImages()
        }
        if enabled { persist() }
        else { UserDefaults.standard.removeObject(forKey: snapshotKey) }
        revision += 1
    }

    func resetAndDisable() {
        isEnabled = false
        snapshot = Snapshot()
        UserDefaults.standard.removeObject(forKey: enabledKey)
        UserDefaults.standard.removeObject(forKey: snapshotKey)
        clearCommentImages()
        revision += 1
    }

    var feedPosts: [HeyPost] { Self.samplePosts }
    var hotSearches: [String] { ["游戏", "Steam", "新手"] }
    var sectionCatalog: [PostSection] { [Self.communitySection, Self.gameSection] }
    var gameCatalog: [GameCatalogItem] {
        [GameCatalogItem(appID: "730", info: Self.gameInfo, section: Self.gameSection)]
    }

    var currentProfile: UserProfile {
        UserProfile(userId: Self.demoUserID, nickname: "审核演示账号", avatar: nil,
                    level: 18, follows: 32 + snapshot.followedUserIDs.count, fans: 268,
                    likes: 1_286 + snapshot.likedPostIDs.count,
                    favours: snapshot.favouritePostIDs.count, ipLocation: "演示资料",
                    nameplate: nil, debug: "")
    }

    func setPostLike(_ postID: String, enabled: Bool) {
        if enabled { snapshot.likedPostIDs.insert(postID) }
        else { snapshot.likedPostIDs.remove(postID) }
        persistAndNotify()
    }

    func isPostLiked(_ postID: String) -> Bool { snapshot.likedPostIDs.contains(postID) }

    func likeCount(for postID: String) -> Int {
        baseLikeCount(postID) + (isPostLiked(postID) ? 1 : 0)
    }

    func setFavourite(_ post: HeyPost, enabled: Bool) {
        snapshot.favouritePostIDs.removeAll { $0 == post.linkId }
        if enabled { snapshot.favouritePostIDs.insert(post.linkId, at: 0) }
        persistAndNotify()
    }

    func isFavourite(_ postID: String) -> Bool { snapshot.favouritePostIDs.contains(postID) }

    func favouritePosts(offset: Int) -> (items: [HeyPost], rawCount: Int) {
        let all = snapshot.favouritePostIDs.compactMap { post(id: $0) }
        return page(all, offset: offset)
    }

    func setFollowing(_ userID: String, enabled: Bool) {
        snapshot.followedUserIDs.removeAll { $0 == userID }
        if enabled { snapshot.followedUserIDs.insert(userID, at: 0) }
        persistAndNotify()
    }

    func isFollowing(_ userID: String) -> Bool { snapshot.followedUserIDs.contains(userID) }

    func users(following: Bool, offset: Int) -> (items: [HeyUser], rawCount: Int) {
        let all = following
            ? snapshot.followedUserIDs.compactMap { user(id: $0) }
            : Self.followers
        return page(all, offset: offset)
    }

    func posts(forAuthor userID: String, offset: Int) -> (items: [HeyPost], rawCount: Int) {
        page(Self.samplePosts.filter { $0.authorId == userID }, offset: offset)
    }

    func profile(for userID: String) -> UserProfile? {
        if userID == Self.demoUserID { return currentProfile }
        guard let user = user(id: userID) else { return nil }
        return UserProfile(userId: user.id, nickname: user.name, avatar: user.avatar,
                           level: user.level, follows: 74, fans: 1_208, likes: 6_420,
                           favours: 86, ipLocation: "演示资料", nameplate: nil, debug: "",
                           isFollowed: isFollowing(userID))
    }

    func posts(matching query: String, offset: Int) -> (posts: [HeyPost], rawCount: Int) {
        let q = SearchQuery.normalize(query).lowercased()
        let matches = Self.samplePosts.filter { post in
            let sectionTerms = post.sections.flatMap { [$0.name] + ($0.supportedPlatforms ?? []) }
            return q.isEmpty || [post.title, post.summary, post.author,
                          sectionTerms.joined(separator: " ")]
                .joined(separator: " ").localizedCaseInsensitiveContains(q)
        }
        let result: (items: [HeyPost], rawCount: Int) = page(matches, offset: offset)
        return (posts: result.items, rawCount: result.rawCount)
    }

    func searchSections(matching query: String, offset: Int) -> (topics: [PostSection], rawCount: Int) {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        var matches = sectionCatalog.filter {
            q.isEmpty || $0.name.localizedCaseInsensitiveContains(q)
        }
        if matches.isEmpty {
            let matchingPosts = posts(matching: q, offset: 0).posts
            var seen = Set<String>()
            matches = matchingPosts.flatMap(\.sections).filter { seen.insert($0.id).inserted }
        }
        let result: (items: [PostSection], rawCount: Int) = page(matches, offset: offset)
        return (topics: result.items, rawCount: result.rawCount)
    }

    func posts(in section: PostSection, offset: Int) -> (posts: [HeyPost], rawCount: Int) {
        let matches = Self.samplePosts.filter { post in
            post.sections.contains { $0.id == section.id || $0.topicId == section.topicId }
        }
        let result: (items: [HeyPost], rawCount: Int) = page(matches, offset: offset)
        return (posts: result.items, rawCount: result.rawCount)
    }

    func detail(for post: HeyPost) -> PostDetail {
        let body = post.summary.isEmpty ? "这是一条用于审核体验的示例帖子。" : post.summary
        return PostDetail(title: post.title, author: post.author, avatar: post.avatar,
                          time: "演示内容", blocks: [
                            ContentBlock(.heading("内容")),
                            ContentBlock(.text(body)),
                            ContentBlock(.quote("演示模式：点赞、收藏和评论只保存在本机，不会发送到小黑盒。")),
                            ContentBlock(.text("你可以继续浏览作者主页、分区和评论，并随时从顶部横幅退出演示模式。"))
                          ], sections: post.sections, likes: likeCount(for: post.linkId),
                          isLiked: isPostLiked(post.linkId), isFavoured: isFavourite(post.linkId),
                          favourCount: 28 + (isFavourite(post.linkId) ? 1 : 0),
                          commentCount: comments(for: post.linkId).count, debug: "")
    }

    func comments(for postID: String) -> [HeyComment] {
        let source = snapshot.commentsByPost[postID] ?? Self.seedComments(for: postID)
        return source.map(normalizedComment)
    }

    func addComment(postID: String, rootID: String, replyID: String, text: String, imageData: Data?) {
        var items = comments(for: postID)
        let imageURL = imageData.flatMap(saveCommentImage)
        let comment = HeyComment(id: "review-comment-\(UUID().uuidString)",
                                 userName: currentProfile.nickname, avatar: nil, content: text,
                                 time: "刚刚", location: "演示数据", likes: 0, isLiked: false,
                                 isOwner: false, childCount: 0, imageURL: imageURL,
                                 children: [], userId: Self.demoUserID, userLevel: currentProfile.level)
        if !rootID.isEmpty, let index = items.firstIndex(where: { $0.id == rootID }) {
            var root = items[index]
            root.children.append(comment)
            root.childCount = root.children.count
            items[index] = root
        } else {
            items.insert(comment, at: 0)
        }
        snapshot.commentsByPost[postID] = items
        persistAndNotify()
    }

    func toggleCommentLike(_ commentID: String) -> Bool {
        if snapshot.likedCommentIDs.contains(commentID) {
            snapshot.likedCommentIDs.remove(commentID)
        } else {
            snapshot.likedCommentIDs.insert(commentID)
        }
        persistAndNotify()
        return snapshot.likedCommentIDs.contains(commentID)
    }

    static let reportReasons = ["垃圾广告", "色情低俗", "人身攻击", "违法违规", "其他"]

    /// 演示举报只保存在本机，不会发送给小黑盒。
    func submitReport(targetID: String) {
        var set = snapshot.reportedIDs ?? []
        set.insert(targetID)
        snapshot.reportedIDs = set
        persistAndNotify()
    }

    func isReported(_ targetID: String) -> Bool { snapshot.reportedIDs?.contains(targetID) ?? false }

    func isCommentLiked(_ commentID: String) -> Bool {
        snapshot.likedCommentIDs.contains(commentID)
    }

    func gameInfo(for gameID: String) -> GameInfo? {
        gameID == Self.gameSection.gameId ? Self.gameInfo : nil
    }

    func isLocalCommentImage(_ url: URL) -> Bool {
        guard url.isFileURL else { return false }
        let root = Self.commentImagesDirectory.standardizedFileURL.path + "/"
        return url.standardizedFileURL.path.hasPrefix(root)
    }

    private func saveCommentImage(_ data: Data) -> URL? {
        guard data.count <= 5_000_000 else { return nil }
        let directory = Self.commentImagesDirectory
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let url = directory.appendingPathComponent(UUID().uuidString).appendingPathExtension("jpg")
            try data.write(to: url, options: .atomic)
            return url
        } catch {
            return nil
        }
    }

    private func clearCommentImages() {
        try? FileManager.default.removeItem(at: Self.commentImagesDirectory)
    }

    private func persistAndNotify() {
        persist()
        revision += 1
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(snapshot) {
            UserDefaults.standard.set(data, forKey: snapshotKey)
        }
    }

    private func page<T>(_ values: [T], offset: Int) -> (items: [T], rawCount: Int) {
        guard offset >= 0, offset < values.count else { return ([], 0) }
        let items = Array(values.dropFirst(offset).prefix(20))
        return (items, items.count)
    }

    private func post(id: String) -> HeyPost? { Self.samplePosts.first { $0.linkId == id } }
    private func user(id: String) -> HeyUser? { Self.users.first { $0.id == id } }

    private func baseLikeCount(_ id: String) -> Int {
        128 + (Self.samplePosts.firstIndex { $0.linkId == id } ?? 0) * 73
    }

    private func normalizedComment(_ comment: HeyComment) -> HeyComment {
        var result = comment
        let liked = snapshot.likedCommentIDs.contains(comment.id)
        if liked != comment.isLiked {
            result.likes = max(0, comment.likes + (liked ? 1 : -1))
        }
        result.isLiked = liked
        result.children = comment.children.map(normalizedComment)
        return result
    }

    private static let communitySection = PostSection(
        id: "review-demo-community", topicId: "review-demo-community",
        name: "玩家交流", icon: nil, gameId: nil
    )

    private static let gameSection = PostSection(
        id: "review-demo-game-730", topicId: "review-demo-game-730-topic",
        name: "Counter-Strike 2", icon: nil, gameId: "730",
        supportedPlatforms: ["Steam", "Windows"], gameType: "steam"
    )

    private static let users = [
        HeyUser(id: "demo-author-nova", name: "星河玩家", avatar: nil, level: 24),
        HeyUser(id: "demo-author-pixel", name: "像素收藏家", avatar: nil, level: 19),
        HeyUser(id: "demo-author-maple", name: "枫叶档案", avatar: nil, level: 15),
        HeyUser(id: "demo-author-sample", name: "审核演示账号", avatar: nil, level: 18)
    ]

    private static let samplePosts = [
        HeyPost(linkId: "review-demo-post-1", title: "新手也能快速上手：一份实用的游戏设置与练习清单",
                author: "星河玩家", avatar: nil,
                summary: "从基础设置、练习节奏到和队友沟通，整理一套适合新玩家的入门方法。可以先调整灵敏度，再用短时间练习建立稳定手感。",
                images: [], isArticle: true, sections: [communitySection, gameSection],
                authorId: "demo-author-nova", publishedAt: Date().timeIntervalSince1970 - 86_400,
                popularityScore: 982),
        HeyPost(linkId: "review-demo-post-2", title: "最近玩到的几款独立游戏，哪一款最值得推荐？",
                author: "像素收藏家", avatar: nil,
                summary: "这周体验了几款节奏各异的独立游戏。喜欢探索和解谜的玩家，可以从故事驱动的作品开始；偏好挑战的玩家则可以关注动作类。",
                images: [], isArticle: false, sections: [communitySection],
                authorId: "demo-author-pixel", publishedAt: Date().timeIntervalSince1970 - 172_800,
                popularityScore: 641),
        HeyPost(linkId: "review-demo-post-3", title: "周末组队记录：沟通和配合比装备更重要",
                author: "枫叶档案", avatar: nil,
                summary: "和朋友组队时，明确分工、及时报点、复盘关键回合，比盲目追求装备更能提升体验。欢迎补充你的组队建议。",
                images: [], isArticle: false, sections: [communitySection, gameSection],
                authorId: "demo-author-maple", publishedAt: Date().timeIntervalSince1970 - 259_200,
                popularityScore: 417),
        HeyPost(linkId: "review-demo-post-4", title: "审核演示账号的帖子：评论、收藏和关注均为本地示例",
                author: "审核演示账号", avatar: nil,
                summary: "这条内容用于展示个人主页、帖子详情和评论操作。演示模式中的所有互动保存在本机，退出演示模式时会清除。",
                images: [], isArticle: true, sections: [communitySection],
                authorId: demoUserID, publishedAt: Date().timeIntervalSince1970 - 345_600,
                popularityScore: 205)
    ]

    private static let followers = [users[0], users[2], users[1]]

    private static let gameInfo = GameInfo(
        name: "Counter-Strike 2", image: nil, screenshots: [], score: "8.6",
        tags: ["多人竞技", "第一人称射击"], supportedPlatforms: ["Steam", "Windows"],
        facts: [GameFact(label: "当前价格", value: "免费"),
                GameFact(label: "价格状态", value: "免费游戏"),
                GameFact(label: "平台", value: "Steam / Windows")],
        summary: "演示游戏资料：Counter-Strike 2 是一款团队竞技射击游戏。本页展示游戏简介、评分、平台和分区帖子入口。",
        debug: ""
    )

    private static var commentImagesDirectory: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("WeyBox", isDirectory: true)
            .appendingPathComponent("ReviewDemoComments", isDirectory: true)
    }

    private static func seedComments(for postID: String) -> [HeyComment] {
        let authorID = samplePosts.first(where: { $0.linkId == postID })?.authorId ?? "demo-author-nova"
        let author = users.first(where: { $0.id == authorID })?.name ?? "星河玩家"
        let reply = HeyComment(id: "review-reply-\(postID)", userName: author, avatar: nil,
                               content: "谢谢补充！我会把这个建议加到下一版清单里。", time: "1 小时前",
                               location: "演示数据", likes: 12, isLiked: false, isOwner: true,
                               childCount: 0, imageURL: nil, children: [], userId: authorID, userLevel: 24)
        let first = HeyComment(id: "review-comment-a-\(postID)", userName: "像素收藏家", avatar: nil,
                               content: "整理得很清楚，尤其是循序渐进练习这部分。", time: "2 小时前",
                               location: "演示数据", likes: 31, isLiked: false, isOwner: false,
                               childCount: 1, imageURL: nil, children: [reply],
                               userId: "demo-author-pixel", userLevel: 19)
        let second = HeyComment(id: "review-comment-b-\(postID)", userName: "枫叶档案", avatar: nil,
                                content: "我也会先调整设置再开始练习。", time: "3 小时前",
                                location: "演示数据", likes: 8, isLiked: false, isOwner: false,
                                childCount: 0, imageURL: nil, children: [],
                                userId: "demo-author-maple", userLevel: 15)
        return [first, second]
    }
}

/// 全局醒目标识：演示数据仅保存在本机，不会写入真实账号或小黑盒服务器。
struct ReviewDemoBanner: View {
    @ObservedObject private var demo = ReviewDemoStore.shared

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: "checkmark.seal.fill")
            Text("演示")
                .lineLimit(1)
            Button {
                demo.setEnabled(false)
            } label: {
                Image(systemName: "xmark.circle.fill")
            }
            .buttonStyle(.plain)
            .accessibilityLabel("结束演示模式")
        }
        .font(.system(size: 9, weight: .medium))
        .padding(.horizontal, 6)
        .padding(.vertical, 3)
        .foregroundStyle(.white)
        .background(Color.orange.opacity(0.95), in: Capsule())
    }
}

/// 同时支持服务器 HTTPS 图片和演示模式受限目录内的本地评论图片。
struct CommentAttachmentImage: View {
    let url: URL
    @State private var image: UIImage?

    var body: some View {
        Group {
            if ReviewDemoStore.shared.isLocalCommentImage(url) {
                if let image {
                    Image(uiImage: image).resizable().scaledToFit()
                } else {
                    Label("演示图片不可用", systemImage: "photo")
                        .font(.caption2).foregroundStyle(.secondary)
                }
            } else {
                RemoteImage(url: url, fill: false, maxPixels: 400, category: .comment)
            }
        }
        .task(id: url) {
            guard ReviewDemoStore.shared.isLocalCommentImage(url) else { return }
            image = UIImage(contentsOfFile: url.path)
        }
    }
}
