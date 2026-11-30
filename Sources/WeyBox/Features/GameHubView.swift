import SwiftUI

/// 游戏页。当前源码中的通用搜索解析器只支持帖子条目，游戏条目接口尚未验证。
struct GameHubView: View {
    @State private var keyword = ""
    @State private var showUnavailable = false

    var body: some View {
        List {
            Section("游戏") {
                Text("游戏列表和游戏详情接口尚未接入。")
                    .font(.caption2).foregroundStyle(.secondary)
            }
        }
        .navigationTitle("游戏")
        .alert("暂未接入游戏搜索", isPresented: $showUnavailable) {
            Button("知道了", role: .cancel) {}
        } message: {
            Text("当前版本的搜索接口只解析帖子，暂时不能可靠展示游戏条目。")
        }
    }

    private func beginSearch() {
        keyword = SearchQuery.normalize(keyword)
        guard !keyword.isEmpty else { return }
        SearchHistory.shared.add(keyword)
        showUnavailable = true
    }
}
