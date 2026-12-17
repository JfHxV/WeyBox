import SwiftUI
import Combine

@MainActor
final class HotSearchViewModel: ObservableObject {
    @Published var terms: [String] = []
    @Published var isLoading = false
    @Published var hasLoaded = false
    @Published var errorText: String?

    func start() { if !hasLoaded && !isLoading { Task { await load() } } }
    func reload() async { hasLoaded = false; await load() }

    private func load() async {
        guard !isLoading else { return }
        isLoading = true
        errorText = nil
        defer {
            isLoading = false
            hasLoaded = true
        }
        if ReviewDemoStore.shared.isEnabled {
            terms = ReviewDemoStore.shared.hotSearches
            return
        }
        do {
            terms = try await WeyboxAPI.shared.fetchHotSearches()
        } catch {
            errorText = ErrorText.show(error, "加载热门搜索")
        }
    }
}

/// 负一页：搜索。搜索框 + 最近搜索 + 热门搜索。搜索结果页另有相关分区页面。
struct SearchPage: View {
    @ObservedObject private var history = SearchHistory.shared
    @ObservedObject private var demo = ReviewDemoStore.shared
    @StateObject private var hot = HotSearchViewModel()

    @State private var query = ""
    @State private var searchTerm = ""
    @State private var showResults = false

    var body: some View {
        List {
            // 点一下输入关键词（听写 / 涂鸦 / 键盘），输入完成后进入搜索结果
            TextField("搜索帖子", text: $query)
                .submitLabel(.search)
                .onSubmit { search(query) }
                .onChange(of: query) { _ in search(query) }

            if !history.items.isEmpty {
                Section("最近搜索") {
                    ForEach(history.items, id: \.self) { term in
                        Button { search(term) } label: {
                            Label(term, systemImage: "clock.arrow.circlepath")
                                .font(.footnote)
                                .lineLimit(1)
                        }
                        .swipeActions {
                            Button(role: .destructive) { history.remove(term) } label: { Label("删除", systemImage: "trash") }
                        }
                    }
                }
            }

            Section("热门搜索") {
                ForEach(Array(hot.terms.enumerated()), id: \.offset) { index, term in
                    Button { search(term) } label: {
                        HStack(spacing: 6) {
                            Text("\(index + 1)")
                                .font(.caption2.bold())
                                .foregroundStyle(index < 3 ? Color.orange : Color.secondary)
                                .frame(width: 14)
                            Text(term).font(.footnote).lineLimit(1)
                        }
                    }
                }
                if hot.isLoading {
                    ProgressView().frame(maxWidth: .infinity)
                }
                if let e = hot.errorText {
                    VStack(spacing: 6) {
                        Text(e).font(.footnote).foregroundStyle(.red)
                        Button("重试") { Task { await hot.reload() } }
                    }
                }
                if hot.hasLoaded && !hot.isLoading && hot.errorText == nil && hot.terms.isEmpty {
                    Text("暂时没有热门搜索").font(.caption2).foregroundStyle(.secondary)
                }
            }
        }
        .navigationTitle("搜索")
        .navigationBarTitleDisplayMode(.inline)
        .listStyle(.plain)
        .contentMargins(.top, 0, for: .scrollContent)
        .refreshable { await hot.reload() }
        .navigationDestination(isPresented: $showResults) { SearchResultsView(query: searchTerm) }
        .onAppear { hot.start() }
        .onChange(of: demo.isEnabled) { _, _ in Task { await hot.reload() } }
    }

    private func search(_ raw: String) {
        let q = SearchQuery.normalize(raw)
        guard !q.isEmpty else { return }
        query = ""                           // 清空输入框：返回后可以直接搜下一个
        searchTerm = q
        showResults = true
        SearchHistory.shared.add(q)
    }
}
