import SwiftUI
import Combine

/// 帖子详情：左右两页。第一页是正文（含分区入口），第二页是点赞 / 收藏 / 评论。
struct PostDetailView: View {
    let post: HeyPost
    @State private var state: Loadable<PostDetail> = .loading
    @State private var needLogin = false
    @AppStorage("noImages") private var noImages = false
    @AppStorage("debugMode") private var debugMode = false
    @Environment(\.openImage) private var openImage

    var body: some View {
        Group {
            switch state {
            case .loading:
                ProgressView()
            case .failed(let msg):
                ScrollView {
                    VStack(spacing: 8) {
                        Text(msg).font(.footnote).foregroundStyle(.red)
                        if needLogin {
                            NavigationLink("去登录") { LoginView() }
                        }
                        Button("重试") { Task { await load() } }
                    }
                }
            case .loaded(let d):
                TabView {
                    ScrollView { contentPage(d) }
                    CommentsList(linkId: post.linkId) {
                        ActionBar(post: post, detail: d)
                        if d.commentCount > 0 {
                            Text("评论（\(d.commentCount)）").font(.caption.bold())
                        }
                    }
                }
                .tabViewStyle(.page)
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
    }

    private func load() async {
        // 预获取过的内容直接显示，点开就是秒开
        if let cached = ContentCache.shared.detail(for: post.linkId) {
            state = .loaded(cached)
            return
        }
        state = .loading
        do {
            let detail = try await WeyboxAPI.shared.fetchDetail(for: post)
            ContentCache.shared.setDetail(detail, for: post.linkId)
            state = .loaded(detail)
        } catch {
            if (error as? URLError)?.code == .cancelled || error is CancellationError { return }
            if case APIError.needLogin = error { needLogin = true } else { needLogin = false }
            state = .failed(ErrorText.show(error, "加载帖子"))
        }
    }

    // MARK: - 第一页：正文

    @ViewBuilder
    private func contentPage(_ d: PostDetail) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            RichText(d.title).font(.headline)

            // 分区：点一下直接进入该分区，看这个分区下的帖子（游戏分区还有游戏详情）
            ForEach(d.sections.prefix(3)) { s in
                NavigationLink(value: s) {
                    Label(s.name, systemImage: s.isGame ? "gamecontroller" : "square.grid.2x2")
                        .font(.caption2)
                        .lineLimit(1)
                }
            }

            HStack(spacing: 4) {
                if !noImages, let a = d.avatar {
                    RemoteImage(url: a, fill: true, maxPixels: 100, category: .avatar)
                        .frame(width: 16, height: 16)
                        .clipShape(Circle())
                }
                Text(d.author).lineLimit(1)
                Text(d.time)
            }
            .font(.caption2)
            .foregroundStyle(.secondary)

            ForEach(d.blocks) { block in blockView(block) }

            if debugMode && !d.debug.isEmpty {
                Text(d.debug).font(.system(size: 9)).foregroundStyle(.secondary)
            }

            Text("向左滑动：点赞 · 收藏 · 评论")
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity)
        }
        .padding(.horizontal, 4)
    }

    @ViewBuilder
    private func blockView(_ block: ContentBlock) -> some View {
        switch block.kind {
        case .text(let t):
            RichText(t).font(.footnote)
        case .heading(let t):
            Text(t).font(.footnote.bold())
        case .quote(let t):
            RichText(t)
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.leading, 8)
                .overlay(alignment: .leading) {
                    Rectangle().fill(Color.secondary).frame(width: 2)
                }
        case .image(let url, let isVideo):
            if noImages {
                Label(isVideo ? "视频封面（无图模式）" : "图片（无图模式）", systemImage: "photo")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            } else {
                RemoteImage(url: url, fill: false, maxPixels: 700)
                    .frame(maxWidth: .infinity)
                    .overlay {
                        if isVideo {
                            Image(systemName: "play.circle.fill").font(.title2).foregroundStyle(.white)
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .onTapGesture { openImage(url) }
            }
        }
    }
}

/// 点赞 / 收藏。操作后会重新拉一次详情，以服务器返回的状态为准——
/// 如果服务器没有改变状态，界面会如实显示，并给出提示。
struct ActionBar: View {
    let post: HeyPost
    let debug: String
    @AppStorage("debugMode") private var debugMode = false
    @State private var liked: Bool
    @State private var likes: Int?
    @State private var favoured: Bool
    @State private var favourCount: Int?
    @State private var busy = false
    @State private var message: String?

    init(post: HeyPost, detail: PostDetail) {
        self.post = post
        debug = detail.debug
        _liked = State(initialValue: detail.isLiked ?? false)
        _likes = State(initialValue: detail.likes)
        _favoured = State(initialValue: detail.isFavoured ?? false)
        _favourCount = State(initialValue: detail.favourCount)
    }

    var body: some View {
        VStack(spacing: 6) {
            HStack(spacing: 8) {
                Button { Task { await toggleLike() } } label: {
                    ActionPill(icon: liked ? "hand.thumbsup.fill" : "hand.thumbsup",
                               text: likes.map { String($0) } ?? "赞", active: liked, color: .orange)
                }
                Button { Task { await toggleFavour() } } label: {
                    ActionPill(icon: favoured ? "star.fill" : "star",
                               text: favourCount.map { String($0) } ?? "收藏", active: favoured, color: .yellow)
                }
            }
            .buttonStyle(.plain)
            .disabled(busy)

            if let message {
                Text(message).font(.caption2).foregroundStyle(.red)
            }
            if debugMode && favourCount == nil && !debug.isEmpty {
                Text(debug).font(.system(size: 9)).foregroundStyle(.secondary).lineLimit(5)
            }
        }
    }

    private func toggleLike() async {
        busy = true
        defer { busy = false }
        let want = !liked
        let (oldLiked, oldLikes) = (liked, likes)
        liked = want
        if let n = likes { likes = max(0, n + (want ? 1 : -1)) }
        do {
            try await WeyboxAPI.shared.setLinkLike(linkId: post.linkId, like: want)
            message = nil
            if let d = await refetch() {
                if let v = d.isLiked {
                    liked = v
                    if v != want { message = want ? "点赞没有生效" : "服务器没有取消点赞" }
                }
                if let n = d.likes { likes = n }
            }
        } catch {
            liked = oldLiked
            likes = oldLikes
            message = ErrorText.show(error, "点赞")
        }
    }

    private func toggleFavour() async {
        busy = true
        defer { busy = false }
        let want = !favoured
        let (oldFav, oldCount) = (favoured, favourCount)
        favoured = want
        if let n = favourCount { favourCount = max(0, n + (want ? 1 : -1)) }
        do {
            try await WeyboxAPI.shared.setLinkFavour(linkId: post.linkId, on: want)
            message = nil
            if let d = await refetch() {
                if let v = d.isFavoured {
                    favoured = v
                    if v != want { message = want ? "收藏没有生效" : "服务器没有取消收藏" }
                }
                if let n = d.favourCount { favourCount = n }
            }
        } catch {
            favoured = oldFav
            favourCount = oldCount
            message = ErrorText.show(error, "收藏")
        }
    }

    /// 稍等一下再拉详情，避免服务器还没写完
    private func refetch() async -> PostDetail? {
        try? await Task.sleep(nanoseconds: 700_000_000)
        return try? await WeyboxAPI.shared.fetchDetail(for: post)
    }
}
