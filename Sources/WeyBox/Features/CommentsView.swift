import SwiftUI
import Combine

@MainActor
final class CommentsViewModel: ObservableObject {
    @Published var comments: [HeyComment] = []
    @Published var isLoading = false
    @Published var reachedEnd = false
    @Published var errorText: String?

    private let linkId: String
    private var page = 1

    init(linkId: String) { self.linkId = linkId }

    func start() { if comments.isEmpty && !reachedEnd { loadMore() } }
    func loadMore() { Task { await load() } }

    func refresh() async {
        guard !isLoading else { return }
        ContentCache.shared.setComments([], for: linkId)      // 刷新要拿最新的，不用预获取的旧评论
        page = 1
        reachedEnd = false
        comments = []
        await load()
    }

    func loadMoreIfNeeded(current: HeyComment) {
        guard current.id == comments.last?.id else { return }
        loadMore()
    }

    private func load() async {
        guard !isLoading, !reachedEnd else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            let new: [HeyComment]
            if page == 1, let cached = ContentCache.shared.comments(for: linkId), !cached.isEmpty {
                new = cached                       // 预获取的第一页评论
            } else {
                new = try await WeyboxAPI.shared.fetchComments(linkId: linkId, page: page)
            }
            if new.isEmpty {
                reachedEnd = true
            } else {
                let existing = Set(comments.map(\.id))
                comments += new.filter { !existing.contains($0.id) }
                page += 1
            }
            errorText = nil
        } catch {
            errorText = ErrorText.show(error, "加载评论")
        }
    }
}

/// 评论列表。header 放在最上面（帖子的第二页在这里放点赞 / 收藏按钮）。
struct CommentsList<Header: View>: View {
    let linkId: String
    let header: Header
    @StateObject private var vm: CommentsViewModel
    @State private var selected: HeyComment?
    @State private var showDetail = false

    init(linkId: String, @ViewBuilder header: () -> Header) {
        self.linkId = linkId
        self.header = header()
        _vm = StateObject(wrappedValue: CommentsViewModel(linkId: linkId))
    }

    var body: some View {
        List {
            header

            NavigationLink {
                ComposeView(linkId: linkId)
            } label: {
                Label("写评论", systemImage: "square.and.pencil")
            }

            // 每条评论（含它的子评论预览）是同一个组件，用分隔线隔开子评论部分
            ForEach(vm.comments) { c in
                CommentCard(comment: c) {
                    selected = c
                    showDetail = true
                }
                .onAppear { vm.loadMoreIfNeeded(current: c) }
            }

            if vm.isLoading {
                ProgressView().frame(maxWidth: .infinity)
            }
            if let e = vm.errorText {
                VStack(spacing: 6) {
                    Text(e).font(.footnote).foregroundStyle(.red)
                    Button("重试") { vm.loadMore() }
                }
            }
            if vm.reachedEnd {
                Text(vm.comments.isEmpty ? "还没有评论" : "— 到底了 —")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
            }
        }
        .navigationTitle("评论")
        .navigationDestination(isPresented: $showDetail) {
            if let c = selected { CommentDetailView(linkId: linkId, comment: c) }
        }
        .refreshable { await vm.refresh() }
        .onAppear { vm.start() }
    }
}

/// 一条评论 + 它的子评论预览（合在一起）。点一下进入评论详情；点图片全屏看图。
struct CommentCard: View {
    let comment: HeyComment
    let onOpen: () -> Void
    @Environment(\.openImage) private var openImage
    @AppStorage("noImages") private var noImages = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            CommentHeader(comment: comment)

            if let url = comment.imageURL, !noImages {
                RemoteImage(url: url, fill: false, maxPixels: 400, category: .comment)
                    .frame(maxWidth: .infinity)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                    .onTapGesture { openImage(url) }
            }

            if comment.childCount > 0 || !comment.children.isEmpty {
                Divider()                         // 下面是子评论部分
                RepliesPreview(comment: comment)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture(perform: onOpen)
    }
}

struct CommentHeader: View {
    let comment: HeyComment
    @AppStorage("noImages") private var noImages = false

    private var meta: String {
        var parts = [comment.time]
        if !comment.location.isEmpty { parts.append(comment.location) }
        parts.append("♥ \(comment.likes)")
        return parts.joined(separator: " · ")
    }

    var body: some View {
        HStack(alignment: .top, spacing: 6) {
            if !noImages {
                RemoteImage(url: comment.avatar, fill: true, maxPixels: 100, category: .avatar)
                    .frame(width: 20, height: 20)
                    .clipShape(Circle())
            }
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 4) {
                    Text(comment.userName).font(.caption.bold()).lineLimit(1)
                    if comment.isOwner { OwnerBadge() }
                }
                if !comment.content.isEmpty { RichText(comment.content).font(.footnote) }
                Text(meta).font(.caption2).foregroundStyle(.secondary)
            }
        }
    }
}

struct RepliesPreview: View {
    let comment: HeyComment

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            ForEach(comment.children.prefix(2)) { child in
                VStack(alignment: .leading, spacing: 1) {
                    Text(child.userName).font(.caption2.bold()).lineLimit(1)
                    RichText(child.content).font(.caption2).lineLimit(2)
                }
            }
            Text("共 \(max(comment.childCount, comment.children.count)) 条回复 ›")
                .font(.caption2)
                .foregroundStyle(.blue)
        }
    }
}

struct OwnerBadge: View {
    var body: some View {
        Text("楼主")
            .font(.system(size: 10))
            .padding(.horizontal, 4)
            .background(Color.orange.opacity(0.3), in: Capsule())
    }
}
