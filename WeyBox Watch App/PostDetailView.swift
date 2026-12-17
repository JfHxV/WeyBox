import SwiftUI

/// 帖子详情：左右两页。第一页是正文（含分区入口），第二页是点赞 / 收藏 / 评论。
struct PostDetailView: View {
    let post: HeyPost
    var recordsHistory = true
    @State private var state: Loadable<PostDetail> = .loading
    @State private var showLogin = false
    @ObservedObject private var demo = ReviewDemoStore.shared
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
                        if showLogin {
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
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                NavigationLink {
                    ReportPostView(linkId: post.linkId, title: post.title)
                } label: {
                    Text("⚠️")
                        .font(.caption)
                }
                .accessibilityLabel("举报帖子")
            }
        }
        .task {
            if recordsHistory { LocalHistoryStore.shared.record(post) }
            await load()
        }
        .onChange(of: demo.isEnabled) { _, _ in Task { await load() } }
        .onChange(of: demo.revision) { _, _ in
            if demo.isEnabled { state = .loaded(demo.detail(for: post)) }
        }
    }

    private func load() async {
        if demo.isEnabled {
            state = .loaded(demo.detail(for: post))
            return
        }
        // 预获取过的内容直接显示，点开就是秒开
        if let cached = ContentCache.shared.detail(for: post.linkId) {
            state = .loaded(cached)
            return
        }
        state = .loading
        showLogin = false
        do {
            let detail = try await WeyboxAPI.shared.fetchDetail(for: post)
            ContentCache.shared.setDetail(detail, for: post.linkId)
            state = .loaded(detail)
        } catch {
            if (error as? URLError)?.code == .cancelled || error is CancellationError { return }
            if let apiError = error as? APIError {
                switch apiError {
                case .needLogin, .notLoggedIn:
                    showLogin = true
                case .securityVerification:
                    showLogin = false
                default:
                    break
                }
            } else {
                showLogin = false
            }
            state = .failed(ErrorText.show(error, "加载帖子"))
        }
    }

    // MARK: - 第一页：正文

    @ViewBuilder
    private func contentPage(_ d: PostDetail) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            RichText(d.title).font(.headline)

            if !d.sections.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(d.sections.prefix(3)) { s in
                        NavigationLink {
                            SectionView(section: s)
                        } label: {
                            Label(s.name, systemImage: s.isGame ? "gamecontroller" : "square.grid.2x2")
                                .font(.system(size: 9))
                                .lineLimit(1)
                                .minimumScaleFactor(0.75)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 3)
                                .background(Color.blue.opacity(0.12), in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            HStack(spacing: 6) {
                AuthorIdentityLink(userId: post.authorId, name: d.author, avatar: d.avatar, size: 18)
                Text(d.time)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            ForEach(d.blocks) { block in blockView(block) }

            if debugMode && !d.debug.isEmpty {
                Text(d.debug).font(.system(size: 9)).foregroundStyle(.secondary)
            }

            Text("向左滑动：点赞 · 收藏 · 评论")
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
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
            if isVideo && !noImages {
                VideoBlockView(cover: url, video: block.videoURL)
            } else
            if noImages {
                Label(isVideo ? "视频封面（无图模式）" : "图片（无图模式）", systemImage: "photo")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            } else {
                RemoteImage(url: url, fill: false, maxPixels: nil)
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

/// 点赞 / 收藏由服务器确认状态。
struct ActionBar: View {
    let post: HeyPost
    let debug: String
    private let serverDetail: PostDetail
    private let likeEmoji: URL?
    @AppStorage("debugMode") private var debugMode = false
    @ObservedObject private var auth = AuthStore.shared
    @ObservedObject private var demo = ReviewDemoStore.shared
    @State private var liked: Bool
    @State private var likes: Int?
    @State private var favoured: Bool
    @State private var favourCount: Int?
    @State private var busy = false
    @State private var message: String?

    init(post: HeyPost, detail: PostDetail) {
        self.post = post
        debug = detail.debug
        serverDetail = detail
        likeEmoji = SectionEmoji.url(for: detail.sections)
        let demo = ReviewDemoStore.shared
        _liked = State(initialValue: demo.isEnabled ? demo.isPostLiked(post.linkId) : (detail.isLiked ?? false))
        _likes = State(initialValue: detail.likes)
        _favoured = State(initialValue: demo.isEnabled ? demo.isFavourite(post.linkId) : (detail.isFavoured ?? false))
        _favourCount = State(initialValue: detail.favourCount)
    }

    var body: some View {
        VStack(spacing: 6) {
            if auth.isLoggedIn || demo.isEnabled {
                HStack(spacing: 8) {
                    Button { Task { await toggleLike() } } label: {
                        ActionPill(icon: liked ? "hand.thumbsup.fill" : "hand.thumbsup",
                                   text: likes.map { String($0) } ?? "赞", active: liked, color: .orange,
                                   emojiURL: likeEmoji)
                    }
                    Button { Task { await toggleFavour() } } label: {
                        ActionPill(icon: favoured ? "star.fill" : "star",
                                   text: favourCount.map { String($0) } ?? "收藏", active: favoured, color: .yellow)
                    }
                }
                .buttonStyle(.plain)
                .disabled(busy)
            } else {
                HStack(spacing: 8) {
                    ActionPill(icon: "hand.thumbsup", text: likes.map { String($0) } ?? "赞", active: false, color: .orange,
                               emojiURL: likeEmoji)
                    ActionPill(icon: "star", text: favourCount.map { String($0) } ?? "收藏", active: false, color: .yellow)
                }
                .accessibilityElement(children: .combine)
                NavigationLink("登录后可点赞、收藏") { LoginView() }
                    .font(.caption2)
            }

            if let message {
                Text(message).font(.caption2).foregroundStyle(.red)
            }
            if debugMode && favourCount == nil && !debug.isEmpty {
                Text(debug).font(.system(size: 9)).foregroundStyle(.secondary).lineLimit(5)
            }
        }
        .onChange(of: demo.isEnabled) { _, enabled in
            if enabled {
                liked = demo.isPostLiked(post.linkId)
                likes = demo.likeCount(for: post.linkId)
                favoured = demo.isFavourite(post.linkId)
            } else {
                liked = serverDetail.isLiked ?? false
                likes = serverDetail.likes
                favoured = serverDetail.isFavoured ?? false
                favourCount = serverDetail.favourCount
                message = nil
            }
        }
        .onChange(of: demo.revision) { _, _ in
            guard demo.isEnabled else { return }
            liked = demo.isPostLiked(post.linkId)
            likes = demo.likeCount(for: post.linkId)
            favoured = demo.isFavourite(post.linkId)
        }
    }

    private func toggleLike() async {
        if demo.isEnabled {
            let want = !liked
            demo.setPostLike(post.linkId, enabled: want)
            liked = want
            likes = demo.likeCount(for: post.linkId)
            message = "演示互动仅保存在本机"
            return
        }
        guard auth.isLoggedIn else { return }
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
        if demo.isEnabled {
            let want = !favoured
            demo.setFavourite(post, enabled: want)
            favoured = want
            if let count = favourCount { favourCount = max(0, count + (want ? 1 : -1)) }
            message = "演示互动仅保存在本机"
            return
        }
        guard auth.isLoggedIn else { return }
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
