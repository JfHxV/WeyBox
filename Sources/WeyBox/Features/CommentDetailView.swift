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
/// 按钮和帖子页一样：左边点赞，右边回复。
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
                commentBody(comment, isChild: false)

                HStack(alignment: .top, spacing: 8) {
                    CommentLikeAction(linkId: linkId, commentId: comment.id, likes: comment.likes, liked: comment.isLiked)
                    NavigationLink {
                        ComposeView(linkId: linkId, rootId: comment.id, replyId: comment.id,
                                    hint: "回复 \(comment.userName)")
                    } label: {
                        ActionPill(icon: "arrowshape.turn.up.left", text: "回复")
                    }
                    .buttonStyle(.plain)
                }

                Divider()                                   // 下面是子评论部分
                Text("回复（\(max(comment.childCount, vm.children.count))）")
                    .font(.caption.bold())
                    .foregroundStyle(.secondary)

                ForEach(vm.children) { child in
                    commentBody(child, isChild: true)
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

    @ViewBuilder
    private func commentBody(_ c: HeyComment, isChild: Bool) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 4) {
                if !noImages {
                    RemoteImage(url: c.avatar, fill: true, maxPixels: 100, category: .avatar)
                        .frame(width: 18, height: 18)
                        .clipShape(Circle())
                }
                Text(c.userName).font(.caption.bold()).lineLimit(1)
                if c.isOwner { OwnerBadge() }
            }
            if !c.content.isEmpty { RichText(c.content).font(.footnote) }

            if let url = c.imageURL {
                if noImages {
                    Label("图片（无图模式）", systemImage: "photo")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                } else {
                    RemoteImage(url: url, fill: false, maxPixels: 400, category: .comment)
                        .frame(maxWidth: .infinity)
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                        .onTapGesture { openImage(url) }
                }
            }

            HStack(spacing: 6) {
                Text([c.time, c.location].filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                if isChild {
                    // 子评论没有点赞，但可以回复：root 是所在楼层，reply 是被回复的这条
                    NavigationLink {
                        ComposeView(linkId: linkId, rootId: comment.id, replyId: c.id, hint: "回复 \(c.userName)")
                    } label: {
                        Label("回复", systemImage: "arrowshape.turn.up.left")
                            .font(.caption2)
                            .foregroundStyle(Color.blue)
                    }
                    .buttonStyle(.plain)
                }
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

    init(linkId: String, commentId: String, likes: Int, liked: Bool) {
        self.linkId = linkId
        self.commentId = commentId
        _likes = State(initialValue: likes)
        _liked = State(initialValue: liked)
    }

    var body: some View {
        VStack(spacing: 2) {
            Button { Task { await toggle() } } label: {
                ActionPill(icon: liked ? "hand.thumbsup.fill" : "hand.thumbsup", text: "\(likes)", active: liked)
            }
            .buttonStyle(.plain)

            if let message {
                Text(message).font(.system(size: 10)).foregroundStyle(.red)
            }
        }
    }

    private func toggle() async {
        let want = !liked
        let (oldLiked, oldLikes) = (liked, likes)
        liked = want
        likes = max(0, likes + (want ? 1 : -1))
        do {
            try await WeyboxAPI.shared.setCommentLike(commentId: commentId, like: want)
            message = nil
        } catch {
            liked = oldLiked
            likes = oldLikes
            message = ErrorText.show(error, "点赞")
        }
    }
}
