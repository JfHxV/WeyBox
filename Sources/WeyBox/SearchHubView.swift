import SwiftUI

/// 负一页：搜索入口、热门搜索占位及本地搜索历史。
struct SearchHubView: View {
    @State private var query = ""
    @State private var showResults = false

    var body: some View {
        List {
            Section {
                HStack {
                    TextField("搜索游戏、帖子或关键词", text: $query)
                        .submitLabel(.search)
                        .onSubmit { search(query) }
                    Button { search(query) } label: {
                        Image(systemName: "magnifyingglass")
                    }
                    .disabled(SearchQuery.normalize(query).isEmpty)
                }
            }
            Section("热门搜索") {
                Text("热门搜索数据接口尚未接入")
                    .font(.caption2).foregroundStyle(.secondary)
            }
            Section("最近搜索") {
                let history = SearchHistory.shared.items
                if history.isEmpty {
                    Text("暂无搜索记录").font(.caption2).foregroundStyle(.secondary)
                } else {
                    ForEach(history, id: \.self) { item in
                        Button(item) { search(item) }
                            .foregroundStyle(.primary)
                    }
                }
            }
        }
        .navigationDestination(isPresented: $showResults) { SearchResultsView(query: query) }
        .navigationTitle("搜索")
    }

    private func search(_ raw: String) {
        let q = SearchQuery.normalize(raw)
        guard !q.isEmpty else { return }
        SearchHistory.shared.add(q)
        query = q
        showResults = true
    }
}
