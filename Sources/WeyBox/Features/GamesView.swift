import SwiftUI
import Combine

@MainActor
final class GamesViewModel: ObservableObject {
    @Published var sections: [PostSection] = []
    @Published var isLoading = false
    @Published var hasLoaded = false
    @Published var errorText: String?
    @Published var debug = ""

    func start() { if !hasLoaded && !isLoading { Task { await load() } } }

    /// 全量刷新：清空列表重新获取；然后（「自动清除缓存」开启时）清缓存，并刷新用户信息
    func hardRefresh() async {
        guard !isLoading else { return }
        sections = []
        hasLoaded = false
        await load()
        await CacheManager.autoClearIfEnabled()
        await ProfileStore.shared.refresh()
    }

    private func load() async {
        guard !isLoading else { return }
        isLoading = true
        errorText = nil
        defer {
            isLoading = false
            hasLoaded = true
        }
        do {
            let r = try await WeyboxAPI.shared.fetchTopics()
            sections = r.sections
            debug = r.debug
        } catch {
            errorText = ErrorText.show(error, "加载游戏分区")
        }
    }
}

/// 第二页：游戏。搜索过关键词就显示「相关游戏」，否则显示分区目录。
struct GamesView: View {
    @ObservedObject private var context = SearchContext.shared

    var body: some View {
        if context.term.isEmpty {
            SectionDirectory()
        } else {
            RelatedGames(term: context.term).id(context.term)
        }
    }
}

/// 默认内容：游戏 / 话题分区目录
struct SectionDirectory: View {
    @StateObject private var vm = GamesViewModel()
    @AppStorage("debugMode") private var debugMode = false
    @State private var atTop = true

    var body: some View {
        List {
            TopSentinel(atTop: $atTop)

            ForEach(vm.sections) { s in
                NavigationLink(value: s) { SectionRow(section: s) }
            }
            if vm.isLoading {
                ProgressView().frame(maxWidth: .infinity)
            }
            if let e = vm.errorText {
                VStack(spacing: 6) {
                    Text(e).font(.footnote).foregroundStyle(.red)
                    Button("重试") { Task { await vm.hardRefresh() } }
                }
            }
            if vm.hasLoaded && !vm.isLoading && vm.errorText == nil && vm.sections.isEmpty {
                VStack(spacing: 4) {
                    Text("没有获取到分区").font(.footnote).foregroundStyle(.secondary)
                    if debugMode { Text(vm.debug).font(.system(size: 9)).foregroundStyle(.secondary) }
                }
                .frame(maxWidth: .infinity)
            }
        }
        .navigationTitle("游戏")
        .refreshable { await vm.hardRefresh() }
        .pullToRefreshFallback(atTop: $atTop) { await vm.hardRefresh() }
        .onAppear { vm.start() }
    }
}

/// 搜索关键词的相关游戏
struct RelatedGames: View {
    let term: String
    @StateObject private var vm: PagedViewModel<PostSection>

    init(term: String) {
        self.term = term
        _vm = StateObject(wrappedValue: PagedViewModel<PostSection>(what: "相关游戏") { offset in
            let r = try await WeyboxAPI.shared.searchGames(query: term, offset: offset)
            return (r.games, r.rawCount)
        })
    }

    var body: some View {
        PagedList(vm: vm, emptyText: "没有找到相关游戏，换个关键词再搜搜看", header: {
            VStack(alignment: .leading, spacing: 4) {
                Text("「\(term)」相关游戏").font(.caption.bold())
                Button("返回游戏分区") { SearchContext.shared.term = "" }
                    .font(.caption2)
            }
        }, row: { section in
            NavigationLink(value: section) { SectionRow(section: section) }
        })
        .onFullRefresh {
            await CacheManager.autoClearIfEnabled()
            await ProfileStore.shared.refresh()
        }
        .navigationTitle("游戏")
    }
}

struct SectionRow: View {
    let section: PostSection
    @AppStorage("noImages") private var noImages = false

    var body: some View {
        HStack(spacing: 8) {
            if !noImages {
                RemoteImage(url: section.icon, fill: true, maxPixels: 100, category: .postImage)
                    .frame(width: 24, height: 24)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
            }
            Text(section.name).font(.footnote).lineLimit(2)
            if section.isGame {
                Image(systemName: "gamecontroller").font(.caption2).foregroundStyle(.secondary)
            }
        }
    }
}
