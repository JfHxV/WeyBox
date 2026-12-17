import SwiftUI

/// 关注 / 粉丝
struct UserListView: View {
    let kind: WeyboxAPI.UserListKind
    @StateObject private var vm: PagedViewModel<HeyUser>
    @ObservedObject private var auth = AuthStore.shared
    @ObservedObject private var demo = ReviewDemoStore.shared

    init(kind: WeyboxAPI.UserListKind) {
        self.kind = kind
        _vm = StateObject(wrappedValue: PagedViewModel<HeyUser>(what: kind == .following ? "关注" : "粉丝") { offset in
            if ReviewDemoStore.shared.isEnabled {
                let page = ReviewDemoStore.shared.users(following: kind == .following, offset: offset)
                return (page.items, page.rawCount)
            }
            let r = try await WeyboxAPI.shared.fetchUsers(kind, offset: offset)
            return (r.users, r.rawCount)
        })
    }

    var body: some View {
        Group {
            if demo.isEnabled || auth.isLoggedIn {
                PagedList(vm: vm, emptyText: kind == .following ? "还没有关注任何人" : "还没有粉丝") { user in
                    UserRow(user: user)
                }
            } else {
                VStack(spacing: 8) {
                    Text(kind == .following ? "登录后查看关注" : "登录后查看粉丝")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    NavigationLink("登录小黑盒") { LoginView() }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .navigationTitle(kind == .following ? "关注" : "粉丝")
        .onChange(of: demo.isEnabled) { _, _ in Task { await vm.reload() } }
    }
}

struct UserRow: View {
    let user: HeyUser
    @AppStorage("noImages") private var noImages = false

    var body: some View {
        Group {
            if !user.id.isEmpty && user.id != user.name {
                NavigationLink {
                    AuthorProfileView(userId: user.id, name: user.name, avatar: user.avatar)
                } label: {
                    identity
                }
                .buttonStyle(.plain)
            } else {
                identity
            }
        }
    }

    private var identity: some View {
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
        .contentShape(Rectangle())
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
            NavigationLink { PostDetailView(post: post) } label: { PostRow(post: post) }
        }
        .navigationTitle(title)
    }
}

struct FavouritesView: View {
    @ObservedObject private var auth = AuthStore.shared
    @ObservedObject private var demo = ReviewDemoStore.shared

    var body: some View {
        Group {
            if demo.isEnabled {
                PostListScreen(title: "收藏", what: "收藏", emptyText: "还没有收藏") { offset in
                    let page = ReviewDemoStore.shared.favouritePosts(offset: offset)
                    return (page.items, page.rawCount)
                }
            } else if auth.isLoggedIn {
                PostListScreen(title: "收藏", what: "收藏", emptyText: "还没有收藏") { offset in
                    let r = try await WeyboxAPI.shared.fetchFavourites(offset: offset)
                    return (r.posts, r.rawCount)
                }
            } else {
                VStack(spacing: 8) {
                    Text("登录后查看收藏").font(.footnote).foregroundStyle(.secondary)
                    NavigationLink("登录小黑盒") { LoginView() }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .navigationTitle("收藏")
        .id(demo.isEnabled)
    }
}

struct HistoryView: View {
    @ObservedObject private var history = LocalHistoryStore.shared

    var body: some View {
        List {
            ForEach(history.posts) { post in
                NavigationLink { PostDetailView(post: post, recordsHistory: false) } label: { PostRow(post: post) }
            }
            if history.posts.isEmpty {
                Text("还没有浏览记录").font(.footnote).foregroundStyle(.secondary)
            }
        }
        .listStyle(.plain)
        .contentMargins(.top, 0, for: .scrollContent)
        .navigationTitle("历史记录")
    }
}
