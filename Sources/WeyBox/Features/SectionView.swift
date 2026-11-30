import SwiftUI
import Combine

/// 分区页。游戏分区在左边多一页「负一页」：游戏详情；向左滑动是这个分区下的帖子。
struct SectionView: View {
    let section: PostSection
    @State private var tab = 1          // 0 = 负一页（游戏详情），1 = 帖子

    var body: some View {
        if section.topicId == nil {
            GameDetailView(section: section)                         // 只搜到了游戏本身，没有分区
        } else if section.isGame {
            TabView(selection: $tab) {
                GameDetailView(section: section).tag(0)
                SectionPostsView(section: section).tag(1)
            }
            .tabViewStyle(.page)
        } else {
            SectionPostsView(section: section)
        }
    }
}

/// 分区下的帖子
struct SectionPostsView: View {
    let section: PostSection
    @StateObject private var vm: PagedViewModel<HeyPost>

    init(section: PostSection) {
        self.section = section
        let topicId = section.topicId ?? ""
        _vm = StateObject(wrappedValue: PagedViewModel<HeyPost>(what: "分区帖子") { offset in
            let r = try await WeyboxAPI.shared.fetchTopicFeed(topicId: topicId, offset: offset)
            return (r.posts, r.rawCount)
        })
    }

    var body: some View {
        PagedList(vm: vm, emptyText: "这个分区还没有帖子") { post in
            NavigationLink(value: post) { PostRow(post: post) }
        }
        .navigationTitle(section.name)
    }
}

/// 游戏详情（游戏分区的负一页）
struct GameDetailView: View {
    let section: PostSection
    @State private var state: Loadable<GameInfo> = .loading
    @AppStorage("debugMode") private var debugMode = false
    @AppStorage("noImages") private var noImages = false

    var body: some View {
        ScrollView {
            switch state {
            case .loading:
                ProgressView().padding(.top, 30)
            case .failed(let msg):
                VStack(spacing: 8) {
                    Text(msg).font(.footnote).foregroundStyle(.red)
                    Button("重试") { Task { await load() } }
                }
            case .loaded(let g):
                detail(g)
            }
        }
        .navigationTitle(section.name)
        .task { await load() }
    }

    private func load() async {
        guard let gameId = section.gameId else {
            state = .failed(ErrorText.isDebug ? "这个分区没有游戏 id" : "加载游戏详情出错，请联系开发者")
            return
        }
        state = .loading
        do {
            state = .loaded(try await WeyboxAPI.shared.fetchGameDetail(gameId: gameId))
        } catch {
            if (error as? URLError)?.code == .cancelled || error is CancellationError { return }
            state = .failed(ErrorText.show(error, "加载游戏详情"))
        }
    }

    @ViewBuilder
    private func detail(_ g: GameInfo) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if !noImages, let image = g.image {
                RemoteImage(url: image, fill: true, maxPixels: 500, category: .postImage)
                    .frame(height: 90)
                    .frame(maxWidth: .infinity)
                    .clipped()
                    .clipShape(RoundedRectangle(cornerRadius: 8))
            }
            Text(g.name.isEmpty ? section.name : g.name).font(.headline)
            if !g.score.isEmpty {
                Label(g.score, systemImage: "star.fill").font(.footnote).foregroundStyle(.yellow)
            }
            if !g.tags.isEmpty {
                Text(g.tags.joined(separator: " · ")).font(.caption2).foregroundStyle(.secondary)
            }
            ForEach(g.facts) { fact in
                HStack(alignment: .top, spacing: 4) {
                    Text(fact.label).foregroundStyle(.secondary)
                    Text(fact.value)
                }
                .font(.caption2)
            }
            if !g.summary.isEmpty {
                Text(g.summary).font(.caption2)
            }
            if section.topicId != nil {
                Text("向左滑动：查看这个分区的帖子 ›")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
            }
            if debugMode {
                Text(g.debug).font(.system(size: 9)).foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 4)
    }
}
