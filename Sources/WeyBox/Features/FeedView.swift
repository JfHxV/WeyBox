import SwiftUI
import Combine

@MainActor
final class FeedViewModel: ObservableObject {
    @Published var posts: [HeyPost] = []
    @Published var isLoading = false
    @Published var errorText: String?
    private var offset = 0

    func start() { if posts.isEmpty { reload() } }
    func reload() { Task { await load(reset: true, pull: false) } }

    /// 全量刷新：清空当前所有帖子，向服务器重新获取一批全新的内容。
    /// 拿到新内容之后，如果设置里的「自动清除缓存」开着，再按优先顺序清除旧缓存
    /// （帖子图片 → 作者头像 → 帖子内容 → 评论；用户自己的头像不清除），最后预获取新帖子。
    func hardRefresh() async {
        guard !isLoading else { return }
        posts = []
        offset = 0
        errorText = nil
        Prefetcher.shared.reset()
        await load(reset: true, pull: true)
    }

    func loadMoreIfNeeded(current: HeyPost) {
        guard current.id == posts.last?.id else { return }
        Task { await load(reset: false, pull: false) }
    }

    private func load(reset: Bool, pull: Bool) async {
        guard !isLoading else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            let new = try await WeyboxAPI.shared.fetchFeed(offset: reset ? 0 : offset, pull: pull)
            if reset && pull { await CacheManager.autoClearIfEnabled() }
            if reset {
                posts = new
                offset = new.count
            } else {
                let existing = Set(posts.map(\.id))
                posts += new.filter { !existing.contains($0.id) }
                offset += new.count
            }
            errorText = nil
            Prefetcher.shared.enqueue(new)
        } catch {
            errorText = ErrorText.show(error, "加载帖子")
        }
    }
}

/// 第一页：动态列表。在列表顶部继续下拉，会清空并重新获取全部帖子。（搜索在左边的负一页）
struct FeedView: View {
    @StateObject private var vm = FeedViewModel()
    @ObservedObject private var net = NetworkMonitor.shared
    @State private var atTop = true

    var body: some View {
        List {
            TopSentinel(atTop: $atTop)

            if !net.isOnline {
                Text("当前没有网络连接，请检查手表的 Wi-Fi / iPhone 连接。")
                    .font(.caption2)
                    .foregroundStyle(.orange)
            }

            ForEach(vm.posts) { post in
                NavigationLink(value: post) { PostRow(post: post) }
                    .onAppear { vm.loadMoreIfNeeded(current: post) }
            }

            if vm.isLoading {
                ProgressView().frame(maxWidth: .infinity)
            }
            if let e = vm.errorText {
                VStack(spacing: 6) {
                    Text(e).font(.footnote).foregroundStyle(.red)
                    Button("重试") { vm.reload() }
                }
            }
        }
        .navigationTitle("WeyBox")
        .refreshable { await vm.hardRefresh() }
        .pullToRefreshFallback(atTop: $atTop) { await vm.hardRefresh() }
        .onAppear { vm.start() }
    }
}

struct PostRow: View {
    let post: HeyPost
    @AppStorage("noImages") private var noImages = false
    @AppStorage("showPreview") private var showPreview = true

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            RichText(post.title).font(.headline).lineLimit(3)

            // 图片预览：最多 2 张（无图模式下不显示）
            if showPreview && !noImages && !post.images.isEmpty {
                HStack(spacing: 4) {
                    ForEach(Array(post.images.prefix(2)), id: \.self) { url in
                        RemoteImage(url: url, fill: true, maxPixels: 300)
                            .frame(height: 64)
                            .frame(maxWidth: .infinity)
                            .clipped()
                            .clipShape(RoundedRectangle(cornerRadius: 6))
                    }
                }
            }

            HStack(spacing: 4) {
                if !noImages, let a = post.avatar {
                    RemoteImage(url: a, fill: true, maxPixels: 100, category: .avatar)
                        .frame(width: 14, height: 14)
                        .clipShape(Circle())
                }
                Text(post.author).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                if post.isArticle { Text("文章").font(.caption2).foregroundStyle(.orange) }
                if let s = post.sections.first {
                    Text("· \(s.name)").font(.caption2).foregroundStyle(.blue).lineLimit(1)
                }
            }
        }
    }
}
