import Foundation

/// 帖子所属的分区（小黑盒里的「话题 / 社区」）。游戏分区带 gameId，会多一个游戏详情页。
struct PostSection: Identifiable, Hashable {
    let id: String            // 唯一标识：分区 id；没有分区 id 的游戏用 "game-xxx"
    let topicId: String?      // 取这个分区下的帖子用；nil = 没有帖子列表（比如只搜到了游戏本身）
    let name: String
    let icon: URL?
    let gameId: String?       // 游戏分区对应的游戏 id（steam_appid / game_id 等）
    var isGame: Bool { gameId != nil }
}

struct HeyPost: Identifiable, Hashable {
    let linkId: String
    let title: String
    let author: String
    let avatar: URL?
    let summary: String
    let images: [URL]
    let isArticle: Bool
    var sections: [PostSection] = []
    var id: String { linkId }
}

struct ContentBlock: Identifiable {
    enum Kind {
        case text(String)
        case heading(String)
        case quote(String)
        case image(URL, isVideo: Bool)
    }
    let id = UUID()
    let kind: Kind
    init(_ kind: Kind) { self.kind = kind }
}

struct PostDetail {
    var title: String
    var author: String
    var avatar: URL?
    var time: String
    var blocks: [ContentBlock]
    var sections: [PostSection]
    // 下面几个字段名是推测的：找不到时为 nil（界面不会显示 / 不会用来覆盖本地状态）
    var likes: Int?
    var isLiked: Bool?
    var isFavoured: Bool?
    var favourCount: Int?
    var commentCount: Int
    var debug: String
}

struct HeyComment: Identifiable, Hashable {
    let id: String
    let userName: String
    let avatar: URL?
    let content: String
    let time: String
    let location: String
    var likes: Int
    var isLiked: Bool
    let isOwner: Bool
    let childCount: Int
    let imageURL: URL?
    var children: [HeyComment] = []
}

struct UserProfile {
    var userId: String
    var nickname: String
    var avatar: URL?
    var level: Int
    var follows: Int         // 关注
    var fans: Int            // 粉丝
    var likes: Int           // 获赞
    var favours: Int         // 收藏
    var ipLocation: String   // IP 属地（服务器返回的，没有就是空）
    var nameplate: URL?      // 官方铭牌（动态）
    var debug: String        // 找不到某些字段时，用来排查字段名
}

/// 关注 / 粉丝列表里的一个用户
struct HeyUser: Identifiable, Hashable {
    let id: String
    let name: String
    let avatar: URL?
    let level: Int
}

struct HeyMessage: Identifiable, Hashable {
    let id: String
    let userName: String
    let avatar: URL?
    let text: String
    let time: String
    let linkId: String?
    let postTitle: String
}

struct GameFact: Identifiable {
    let id = UUID()
    let label: String
    let value: String
}

struct GameInfo {
    var name: String
    var image: URL?
    var score: String
    var tags: [String]
    var facts: [GameFact]
    var summary: String
    var debug: String
}

enum Loadable<T> {
    case loading
    case loaded(T)
    case failed(String)
}
