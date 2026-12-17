import SwiftUI
import Combine

@MainActor
final class SearchViewModel: ObservableObject {
    @Published var posts: [HeyPost] = []
    @Published var isLoading = false
    @Published var reachedEnd = false
    @Published var hasLoaded = false
    @Published var errorText: String?
    @Published private(set) var query: String

    private var offset = 0
    private var generation = 0          // 每次换关键词 +1，用来丢弃上一个关键词还没回来的结果

    init(query: String) { self.query = query }

    func start() { if !hasLoaded && !isLoading && errorText == nil { loadMore() } }
    func loadMore() { Task { await load() } }

    func loadMoreIfNeeded(current: HeyPost) {
        guard current.id == posts.last?.id else { return }
        loadMore()
    }

    /// 换一个关键词重新搜索
    func search(_ newQuery: String) {
        generation += 1
        query = newQuery
        posts = []
        offset = 0
        reachedEnd = false
        hasLoaded = false
        errorText = nil
        isLoading = false
        loadMore()
    }

    private func load() async {
        guard !isLoading, !reachedEnd else { return }
        let gen = generation
        let q = query
        isLoading = true
        errorText = nil
        defer {
            if gen == generation {
                isLoading = false
                hasLoaded = true
            }
        }
        do {
            if ReviewDemoStore.shared.isEnabled {
                let result = ReviewDemoStore.shared.posts(matching: q, offset: offset)
                guard gen == generation else { return }
                offset += result.rawCount
                let existing = Set(posts.map(\.id))
                posts += result.posts.filter { !existing.contains($0.id) }
                if result.rawCount == 0 { reachedEnd = true }
                return
            }
            // 一页里可能全是游戏 / 话题等非帖子条目：最多连续再翻 3 页，免得列表看起来「卡住」
            for _ in 0..<3 {
                let (found, raw) = try await WeyboxAPI.shared.searchPosts(query: q, offset: offset)
                guard gen == generation else { return }
                if raw == 0 {
                    reachedEnd = true
                    return
                }
                offset += raw
                let existing = Set(posts.map(\.id))
                let fresh = found.filter { !existing.contains($0.id) }
                posts += fresh
                if !fresh.isEmpty { return }
            }
        } catch {
            guard gen == generation else { return }
            if (error as? URLError)?.code == .cancelled || error is CancellationError { return }
            errorText = ErrorText.show(error, "搜索")
        }
    }

}

/// 搜索结果第一页是帖子，第二页是相关分区；输入框可直接换关键词。
struct SearchResultsView: View {
    @StateObject private var vm: SearchViewModel
    @State private var text: String
    @State private var selectedPage = 0
    @ObservedObject private var demo = ReviewDemoStore.shared

    init(query: String) {
        _vm = StateObject(wrappedValue: SearchViewModel(query: query))
        _text = State(initialValue: query)
    }

    var body: some View {
        TabView(selection: $selectedPage) {
            postsPage
                .tag(0)
            RelatedSectionsSearchPage(term: vm.query)
                .id(vm.query)
                .tag(1)
        }
        .tabViewStyle(.page)
        .navigationTitle(selectedPage == 0 ? "搜索结果" : "相关分区")
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: demo.isEnabled) { _, _ in vm.search(vm.query) }
    }

    private var postsPage: some View {
        List {
            TextField("搜索帖子", text: $text)
                .submitLabel(.search)
                .onSubmit { resubmit() }
                .onChange(of: text) { resubmit() }

            ForEach(vm.posts) { post in
                // 搜索结果本身由 SearchPage 的 isPresented 导航打开；使用显式目标，
                // 避免 watchOS 在内层分页 TabView 中再次解析外层 HeyPost 路由。
                NavigationLink { PostDetailView(post: post) } label: { PostRow(post: post) }
                    .onAppear { vm.loadMoreIfNeeded(current: post) }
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
            if vm.hasLoaded && !vm.isLoading && vm.errorText == nil && vm.posts.isEmpty {
                Text("没有找到相关帖子").font(.footnote).foregroundStyle(.secondary).frame(maxWidth: .infinity)
            } else if vm.reachedEnd && !vm.posts.isEmpty {
                Text("— 到底了 —").font(.caption2).foregroundStyle(.secondary).frame(maxWidth: .infinity)
            }
        }
        .listStyle(.plain)
        .contentMargins(.top, 0, for: .scrollContent)
        .onAppear { vm.start() }
    }

    private func resubmit() {
        let q = SearchQuery.normalize(text)
        guard !q.isEmpty, q != vm.query else { return }
        text = q                                       // 把整理后的关键词写回输入框
        SearchHistory.shared.add(q)
        vm.search(q)
    }
}

private struct RelatedSectionsSearchPage: View {
    let term: String
    @StateObject private var vm: PagedViewModel<PostSection>
    @ObservedObject private var demo = ReviewDemoStore.shared

    init(term: String) {
        self.term = term
        _vm = StateObject(wrappedValue: PagedViewModel<PostSection>(what: "相关分区") { offset in
            if ReviewDemoStore.shared.isEnabled {
                let result = ReviewDemoStore.shared.searchSections(matching: term, offset: offset)
                return (result.topics, result.rawCount)
            }
            let result = try await WeyboxAPI.shared.searchTopics(query: term, offset: offset)
            return (result.topics, result.rawCount)
        })
    }

    var body: some View {
        PagedList(vm: vm, emptyText: "没有找到相关分区") {
            Text("「\(term)」相关分区")
                .font(.caption.bold())
        } row: { section in
            NavigationLink { SectionView(section: section) } label: { SectionRow(section: section) }
        }
        .onChange(of: demo.isEnabled) { _, _ in Task { await vm.reload() } }
    }
}
