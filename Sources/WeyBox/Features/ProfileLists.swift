import SwiftUI

/// 关注 / 粉丝
struct UserListView: View {
    let kind: WeyboxAPI.UserListKind
    @StateObject private var vm: PagedViewModel<HeyUser>

    init(kind: WeyboxAPI.UserListKind) {
        self.kind = kind
        _vm = StateObject(wrappedValue: PagedViewModel<HeyUser>(what: kind == .following ? "关注" : "粉丝") { offset in
            let r = try await WeyboxAPI.shared.fetchUsers(kind, offset: offset)
            return (r.users, r.rawCount)
        })
    }

    var body: some View {
        PagedList(vm: vm, emptyText: kind == .following ? "还没有关注任何人" : "还没有粉丝") { user in
            UserRow(user: user)
        }
        .navigationTitle(kind == .following ? "关注" : "粉丝")
    }
}

struct UserRow: View {
    let user: HeyUser
    @AppStorage("noImages") private var noImages = false

    var body: some View {
        HStack(spacing: 8) {
            if !noImages {
                RemoteImage(url: user.avatar, fill: true, maxPixels: 100, category: .avatar)
                    .frame(width: 24, height: 24)
                    .clipShape(Circle())
            }
            Text(user.name).font(.footnote).lineLimit(1)
            if user.level > 0 {
                Text("Lv.\(user.level)").font(.caption2).foregroundStyle(.orange)
            }
        }
    }
}

/// 帖子列表（收藏 / 历史共用）
struct PostListScreen: View {
    let title: String
    let emptyText: String
    @StateObject private var vm: PagedViewModel<HeyPost>

    init(title: String, what: String, emptyText: String,
         fetch: @escaping (Int) async throws -> (items: [HeyPost], rawCount: Int)) {
        self.title = title
        self.emptyText = emptyText
        _vm = StateObject(wrappedValue: PagedViewModel<HeyPost>(what: what, fetch: fetch))
    }

    var body: some View {
        PagedList(vm: vm, emptyText: emptyText) { post in
            NavigationLink(value: post) { PostRow(post: post) }
        }
        .navigationTitle(title)
    }
}

struct FavouritesView: View {
    var body: some View {
        PostListScreen(title: "收藏", what: "收藏", emptyText: "还没有收藏") { offset in
            let r = try await WeyboxAPI.shared.fetchFavourites(offset: offset)
            return (r.posts, r.rawCount)
        }
    }
}

struct HistoryView: View {
    var body: some View {
        PostListScreen(title: "历史记录", what: "历史记录", emptyText: "还没有浏览记录") { offset in
            let r = try await WeyboxAPI.shared.fetchHistory(offset: offset)
            return (r.posts, r.rawCount)
        }
    }
}
