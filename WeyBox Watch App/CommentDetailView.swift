import SwiftUI
import Combine

/// 某一层楼的全部回复。先显示列表里已有的回复，再尝试拉取完整列表。
@MainActor
final class SubCommentsViewModel: ObservableObject {
    @Published var children: [HeyComment]
    @Published var isLoading = false
    @Published var errorText: String?

    private let linkId: String
    private let rootId: String
    private let total: Int
    private var finished: Bool

    init(linkId: String, parent: HeyComment) {
        self.linkId = linkId
        rootId = parent.id
        total = parent.childCount
        children = parent.children
        finished = parent.childCount <= parent.children.count
    }

    func start() { if !finished { loadAll() } }
    func loadAll() { Task { await load() } }

    private func load() async {
        guard !isLoading else { return }
        isLoading = true
        defer { isLoading = false }
        if ReviewDemoStore.shared.isEnabled {
            children = ReviewDemoStore.shared.comments(for: linkId)
                .first(where: { $0.id == rootId })?.children ?? children
            finished = true
            errorText = nil
            return
        }
        do {
            var all: [HeyComment] = []
            var offset = 0
            while all.count < 200 {
                let page = try await WeyboxAPI.shared.fetchSubComments(linkId: linkId, rootId: rootId, offset: offset)
                let existing = Set(all.map(\.id))
                let fresh = page.filter { !existing.contains($0.id) }
                if fresh.isEmpty { break }           // 服务器没有翻页或已到底
                all += fresh
                offset += page.count
                if all.count >= total || page.count < 20 { break }
            }
            if all.count > children.count { children = all }
            finished = true
            errorText = nil
        } catch {
            errorText = ErrorText.show(error, "加载全部回复")
        }
    }
}

/// 评论详情：评论和它的子评论合在同一张卡片里，中间用分隔线隔开；
/// 真实账号回复需要登录，演示模式回复仅保存在本机。
struct CommentDetailView: View {
    let linkId: String
    let comment: HeyComment
    @StateObject private var vm: SubCommentsViewModel
    @Environment(\.openImage) private var openImage
    @AppStorage("noImages") private var noImages = false

    init(linkId: String, comment: HeyComment) {
        self.linkId = linkId
        self.comment = comment
        _vm = StateObject(wrappedValue: SubCommentsViewModel(linkId: linkId, parent: comment))
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                commentBody(comment)

                CommentLikeAction(linkId: linkId, commentId: comment.id, likes: comment.likes, liked: comment.isLiked)

                Divider()                                   // 下面是子评论部分
                Text("回复（\(max(comment.childCount, vm.children.count))）")
                    .font(.caption.bold())
                    .foregroundStyle(.secondary)

                ForEach(vm.children) { child in
                    commentBody(child)
                    if child.id != vm.children.last?.id { Divider() }
                }

                if vm.isLoading {
                    ProgressView().frame(maxWidth: .infinity)
                }
                if let e = vm.errorText {
                    VStack(spacing: 6) {
                        Text(e).font(.caption2).foregroundStyle(.red)
                        Button("重试") { vm.loadAll() }
                    }
                }
            }
            .padding(8)
            .background(Color.gray.opacity(0.15), in: RoundedRectangle(cornerRadius: 12))
        }
        .navigationTitle("评论详情")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { vm.start() }
    }

    /// 评论详情显示具体时间；没有时间戳时退回列表里的相对日期。
    static func exactTime(_ c: HeyComment) -> String {
        guard let t = c.createdAt else { return c.time }
        let df = DateFormatter()
        df.dateFormat = "yyyy-MM-dd HH:mm"
        return df.string(from: Date(timeIntervalSince1970: t))
    }

    @ViewBuilder
    private func commentBody(_ c: HeyComment) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 4) {
                AuthorIdentityLink(userId: c.userId, name: c.userName, avatar: c.avatar, size: 18)
                CommentUserLevelBadge(level: c.userLevel)
                if c.isOwner { OwnerBadge() }
                if c.isCy == true { CyBadge() }
            }
            if !c.content.isEmpty { RichText(c.content).font(.footnote) }

            if let url = c.imageURL {
                if noImages {
                    Label("图片（无图模式）", systemImage: "photo")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                } else {
                    CommentAttachmentImage(url: url)
                        .frame(maxWidth: .infinity)
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                        .onTapGesture { openImage(url) }
                }
            }

            HStack(spacing: 6) {
                Text([Self.exactTime(c), c.location].filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)
                NavigationLink {
                    ReportPostView(linkId: linkId, title: c.content, commentId: c.id)
                } label: {
                    Text("⚠️").font(.caption2)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("举报评论")
            }
        }
    }
}

/// 评论点赞：外观和帖子页的点赞按钮一样（乐观更新，失败回滚）
struct CommentLikeAction: View {
    let linkId: String
    let commentId: String
    @State private var liked: Bool
    @State private var likes: Int
    @State private var message: String?
    @ObservedObject private var demo = ReviewDemoStore.shared
    @ObservedObject private var auth = AuthStore.shared
    private let serverLiked: Bool
    private let serverLikes: Int

    init(linkId: String, commentId: String, likes: Int, liked: Bool) {
        self.linkId = linkId
        self.commentId = commentId
        serverLiked = liked
        serverLikes = likes
        _likes = State(initialValue: likes)
        _liked = State(initialValue: ReviewDemoStore.shared.isEnabled
            ? ReviewDemoStore.shared.isCommentLiked(commentId) : liked)
    }

    var body: some View {
        VStack(spacing: 2) {
            if auth.isLoggedIn || demo.isEnabled {
                Button { Task { await toggle() } } label: {
                    ActionPill(icon: liked ? "hand.thumbsup.fill" : "hand.thumbsup", text: "\(likes)", active: liked)
                }
                .buttonStyle(.plain)
            } else {
                NavigationLink { LoginView() } label: {
                    ActionPill(icon: "hand.thumbsup", text: "\(likes)", active: false)
                }
                .buttonStyle(.plain)
            }

            if let message {
                Text(message).font(.system(size: 10)).foregroundStyle(.red)
            }
        }
        .onChange(of: demo.isEnabled) { _, enabled in
            if enabled {
                liked = demo.isCommentLiked(commentId)
            } else {
                liked = serverLiked
                likes = serverLikes
                message = nil
            }
        }
    }

    private func toggle() async {
        if demo.isEnabled {
            let wasLiked = liked
            liked = demo.toggleCommentLike(commentId)
            likes = max(0, likes + (liked ? 1 : -1))
            if wasLiked == liked { return }
            message = "演示互动仅保存在本机"
            return
        }
        guard auth.isLoggedIn else { return }
        let want = !liked
        let (oldLiked, oldLikes) = (liked, likes)
        liked = want
        likes = max(0, likes + (want ? 1 : -1))
        do {
            try await WeyboxAPI.shared.setCommentLike(commentId: commentId, like: want)
            message = nil
            // 和帖子一样：成功后回读服务器状态，以服务器为准
            if let server = await WeyboxAPI.shared.fetchCommentState(linkId: linkId, commentId: commentId) {
                liked = server.liked
                likes = server.likes
                if server.liked != want { message = "服务器未接受，请稍后重试" }
            }
        } catch {
            liked = oldLiked
            likes = oldLikes
            message = ErrorText.show(error, "点赞")
        }
    }

}

/// “Cy”插眼标记（字段为推测，仅在服务器标出时显示）
struct CyBadge: View {
    var body: some View {
        Label("Cy", systemImage: "eye.fill")
            .font(.system(size: 9, weight: .semibold))
            .padding(.horizontal, 4).padding(.vertical, 1)
            .background(Color.purple.opacity(0.2), in: Capsule())
            .foregroundStyle(.purple)
    }
}
