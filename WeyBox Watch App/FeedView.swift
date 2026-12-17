import SwiftUI
import Combine

@MainActor
final class FeedViewModel: ObservableObject {
    @Published var posts: [HeyPost] = []
    @Published var isLoading = false
    @Published var errorText: String?
    private var offset = 0
    private var generation = 0
    private var isHardRefreshing = false

    func start() { if posts.isEmpty { reload() } }
    func reload() { Task { await load(reset: true, pull: false) } }

    /// 全量刷新：清空当前所有帖子，向服务器重新获取一批全新的内容。
    /// 刷新开始时清空列表；成功后清理旧缓存并预获取新帖子，失败时恢复旧列表。
    func hardRefresh() async {
        guard !isHardRefreshing else { return }
        isHardRefreshing = true
        defer { isHardRefreshing = false }
        let previousPosts = posts
        let previousOffset = offset
        generation += 1
        isLoading = false
        errorText = nil
        posts = []
        offset = 0
        Prefetcher.shared.reset()
        await load(reset: true, pull: true)
        if errorText != nil {
            posts = previousPosts
            offset = previousOffset
            Prefetcher.shared.enqueue(previousPosts)
        }
    }

    func loadMoreIfNeeded(current: HeyPost) {
        guard current.id == posts.last?.id else { return }
        Task { await load(reset: false, pull: false) }
    }

    private func load(reset: Bool, pull: Bool) async {
        guard !isLoading else { return }
        let requestGeneration = generation
        isLoading = true
        defer {
            if requestGeneration == generation { isLoading = false }
        }
        do {
            if ReviewDemoStore.shared.isEnabled {
                let all = ReviewDemoStore.shared.feedPosts
                if reset {
                    posts = all
                    offset = all.count
                } else if offset < all.count {
                    posts.append(contentsOf: all.dropFirst(offset))
                    offset = all.count
                }
                errorText = nil
                return
            }
            let new = try await WeyboxAPI.shared.fetchFeed(offset: reset ? 0 : offset, pull: pull)
            guard requestGeneration == generation else { return }
            if reset && pull { await CacheManager.clearForRefresh() }
            guard requestGeneration == generation else { return }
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
            guard requestGeneration == generation else { return }
            errorText = ErrorText.show(error, "加载帖子")
        }
    }
}

/// 第一页：动态列表。在列表顶部继续下拉，会清空并重新获取全部帖子。（搜索在左边的负一页）
struct FeedView: View {
    @StateObject private var vm = FeedViewModel()
    @ObservedObject private var demo = ReviewDemoStore.shared
    @State private var atTop = false

    var body: some View {
        List {
            ForEach(vm.posts) { post in
                NavigationLink(value: post) { PostRow(post: post) }
                    .onAppear {
                        if post.id == vm.posts.first?.id { atTop = true }
                        vm.loadMoreIfNeeded(current: post)
                    }
                    .onDisappear {
                        if post.id == vm.posts.first?.id { atTop = false }
                    }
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
        .navigationBarTitleDisplayMode(.inline)
        .listStyle(.plain)
        .contentMargins(.top, 0, for: .scrollContent)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button { Task { await vm.hardRefresh() } } label: {
                    Image(systemName: "arrow.clockwise").font(.caption)
                }
                .accessibilityLabel("刷新")
            }
        }
        .refreshable { await vm.hardRefresh() }
        .pullToRefreshFallback(atTop: $atTop) { await vm.hardRefresh() }
        .onAppear { vm.start() }
        .onChange(of: demo.isEnabled) { _, _ in vm.reload() }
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
                        Color.clear
                            .frame(height: 64)
                            .frame(maxWidth: .infinity)
                            .overlay { RemoteImage(url: url, fill: true, maxPixels: 300) }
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
                    Text(post.author).font(.system(size: 9)).foregroundStyle(.secondary).lineLimit(1)
                if post.isArticle { Text("文章").font(.system(size: 8)).foregroundStyle(.orange) }
                if let s = post.sections.first {
                    Text("· \(s.name)").font(.system(size: 9)).foregroundStyle(.blue).lineLimit(1)
                }
            }
        }
    }
}
