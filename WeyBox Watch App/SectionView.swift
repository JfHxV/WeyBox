import SwiftUI
import Combine

/// 游戏分区以左右翻页展示详情和帖子；普通分区直接显示帖子。
struct SectionView: View {
    let section: PostSection
    @State private var tab = 0

    var body: some View {
        if section.isGame {
            TabView(selection: $tab) {
                GameDetailView(section: section).tag(0)
                SectionPostsView(section: section).tag(1)
            }
            .tabViewStyle(.page)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if section.topicId != nil {
            SectionPostsView(section: section)
        } else {
            GameDetailView(section: section)
        }
    }
}

@MainActor
private final class SectionPostsViewModel: ObservableObject {
    @Published private(set) var posts: [HeyPost] = []
    @Published private(set) var isLoading = false
    @Published private(set) var reachedEnd = false
    @Published private(set) var errorText: String?

    private let section: PostSection
    private var topicId: String?
    private var offset = 0
    private var generation = 0
    private var lastval = ""

    init(section: PostSection) {
        self.section = section
        topicId = section.topicId
    }

    func start() {
        guard posts.isEmpty, !isLoading, !reachedEnd else { return }
        loadMore()
    }

    func loadMore() {
        Task { await load() }
    }

    func loadMoreIfNeeded(current post: HeyPost) {
        guard post.id == posts.last?.id else { return }
        loadMore()
    }

    @discardableResult
    func reload() async -> Bool {
        guard !isLoading else { return false }
        generation += 1
        let oldPosts = posts
        let oldTopicId = topicId
        let oldOffset = offset
        let oldReachedEnd = reachedEnd
        let oldLastval = lastval
        let requestGeneration = generation
        posts = []
        topicId = section.topicId
        offset = 0
        lastval = ""
        reachedEnd = false
        errorText = nil
        await load()
        guard requestGeneration == generation else { return false }
        let succeeded = errorText == nil
        if !succeeded {
            posts = oldPosts
            topicId = oldTopicId
            offset = oldOffset
            reachedEnd = oldReachedEnd
            lastval = oldLastval
        }
        return succeeded
    }

    private func load() async {
        guard !isLoading, !reachedEnd else { return }
        let requestGeneration = generation
        isLoading = true
        errorText = nil
        defer {
            if requestGeneration == generation { isLoading = false }
        }

        do {
            if ReviewDemoStore.shared.isEnabled {
                let result = ReviewDemoStore.shared.posts(in: section, offset: offset)
                guard requestGeneration == generation else { return }
                offset += result.rawCount
                posts += result.posts
                if result.rawCount == 0 { reachedEnd = true }
                return
            }
            guard let resolvedTopicId = try await resolveTopicId() else {
                throw APIError.server("没有找到该游戏对应的分区")
            }
            guard requestGeneration == generation else { return }
            for _ in 0..<3 {
                let result = try await WeyboxAPI.shared.fetchTopicFeed(
                    topicId: resolvedTopicId, gameId: section.gameId,
                    offset: offset, lastval: lastval
                )
                guard requestGeneration == generation else { return }
                if result.rawCount == 0 {
                    reachedEnd = true
                    return
                }
                offset += result.rawCount
                lastval = result.lastval
                let existing = Set(posts.map(\.id))
                let fresh = result.posts.filter { !existing.contains($0.id) }
                posts += fresh
                if !fresh.isEmpty { return }
            }
        } catch {
            guard requestGeneration == generation else { return }
            if (error as? URLError)?.code == .cancelled || error is CancellationError { return }
            errorText = ErrorText.show(error, "加载分区帖子")
        }
    }

    private func resolveTopicId() async throws -> String? {
        if let topicId, !topicId.isEmpty { return topicId }
        guard section.isGame else { return nil }

        // 游戏目录的 appid 与帖子 topic_id 不同；按官网菜单关联，避免名称翻译或搜索结果缺失。
        if let gameId = section.gameId,
           let id = try await WeyboxAPI.shared.fetchGameTopicID(gameId: gameId) {
            topicId = id
            return id
        }

        let result = try await WeyboxAPI.shared.searchTopics(query: section.name, offset: 0, limit: 20)
        let topics = result.topics.filter { $0.topicId != nil }
        if let gameId = section.gameId,
           let exactGame = topics.first(where: { $0.gameId == gameId }),
           let id = exactGame.topicId {
            topicId = id
            return id
        }
        let normalizedName = HTMLText.plain(section.name).trimmingCharacters(in: .whitespacesAndNewlines)
        if let exactName = topics.first(where: {
            HTMLText.plain($0.name).trimmingCharacters(in: .whitespacesAndNewlines)
                .localizedCaseInsensitiveCompare(normalizedName) == .orderedSame
        }), let id = exactName.topicId {
            topicId = id
            return id
        }
        return nil
    }

}

/// 分区帖子按服务器默认顺序展示；游戏目录条目会先按名称解析对应分区。
struct SectionPostsView: View {
    let section: PostSection
    @StateObject private var vm: SectionPostsViewModel
    @ObservedObject private var demo = ReviewDemoStore.shared

    init(section: PostSection) {
        self.section = section
        _vm = StateObject(wrappedValue: SectionPostsViewModel(section: section))
    }

    var body: some View {
        List {
            ForEach(vm.posts) { post in
                NavigationLink { PostDetailView(post: post) } label: { PostRow(post: post) }
                    .onAppear { vm.loadMoreIfNeeded(current: post) }
            }

            if vm.isLoading {
                ProgressView().frame(maxWidth: .infinity)
            }
            if let error = vm.errorText {
                VStack(spacing: 6) {
                    Text(error).font(.footnote).foregroundStyle(.red)
                    Button("重试") { vm.loadMore() }
                }
            }
            if !vm.isLoading, vm.errorText == nil, vm.posts.isEmpty, vm.reachedEnd {
                Text("这个分区还没有帖子")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
            } else if vm.reachedEnd, !vm.posts.isEmpty {
                Text("— 到底了 —").font(.caption2).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
            }
        }
        .refreshable {
            if await vm.reload() { await CacheManager.clearForRefresh() }
        }
        .navigationTitle(section.name)
        .navigationBarTitleDisplayMode(.inline)
        .listStyle(.plain)
        .contentMargins(.top, 0, for: .scrollContent)
        .onAppear { vm.start() }
        .onChange(of: demo.isEnabled) { _, _ in Task { await vm.reload() } }
    }
}

/// 游戏详情。完整简介在可滚动页面中显示。
struct GameDetailView: View {
    let section: PostSection
    @Environment(\.openImage) private var openImage
    @State private var state: Loadable<GameInfo> = .loading
    @State private var screenshotSelection = 0
    @AppStorage("debugMode") private var debugMode = false
    @AppStorage("noImages") private var noImages = false
    @ObservedObject private var demo = ReviewDemoStore.shared

    var body: some View {
        GeometryReader { proxy in
            ScrollView {
                switch state {
                case .loading:
                    ProgressView().padding(.top, 8)
                case .failed(let message):
                    VStack(spacing: 8) {
                        Text(message).font(.footnote).foregroundStyle(.red)
                            .fixedSize(horizontal: false, vertical: true)
                        Button("重试") { Task { await load() } }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.horizontal, 10)
                case .loaded(let game):
                    detail(game, width: proxy.size.width)
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height, alignment: .top)
            .contentMargins(.top, 0, for: .scrollContent)
        }
        .navigationTitle(section.name)
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
        .onChange(of: demo.isEnabled) { _, _ in Task { await load() } }
    }

    private func load() async {
        guard let gameId = section.gameId else {
            state = .failed(ErrorText.isDebug ? "这个分区没有游戏 id" : "加载游戏详情出错，请联系开发者")
            return
        }
        if ReviewDemoStore.shared.isEnabled,
           let game = ReviewDemoStore.shared.gameInfo(for: gameId) {
            state = .loaded(game)
            return
        }
        state = .loading
        let cached = await GameInfoDiskCache.shared.load(gameId: gameId, gameType: section.gameType)
        guard !Task.isCancelled else { return }
        if let cached { state = .loaded(cached) }

        do {
            var game = try await WeyboxAPI.shared.fetchGameDetail(
                gameId: gameId, knownPlatforms: section.supportedPlatforms ?? [], gameType: section.gameType
            )
            guard !Task.isCancelled else { return }
            if let cached {
                if game.summary.count < cached.summary.count { game.summary = cached.summary }
                if game.screenshots.count < cached.screenshots.count { game.screenshots = cached.screenshots }
                if game.image == nil { game.image = cached.image }
                if game.tags.isEmpty { game.tags = cached.tags }
                if game.facts.isEmpty { game.facts = cached.facts }
                game.supportedPlatforms = GamePlatforms.merge(game.supportedPlatforms, cached.supportedPlatforms)
            }
            state = .loaded(game)
            await GameInfoDiskCache.shared.save(game, gameId: gameId, gameType: section.gameType)

            // 先显示游戏基础资料，再并行补充简介、平台和截图，避免慢接口挡住首屏。
            let supplement = await WeyboxAPI.shared.fetchGameDetailSupplement(
                gameId: gameId, gameType: section.gameType
            )
            guard !Task.isCancelled, case .loaded(var updated) = state else { return }
            if let summary = supplement.summary, summary.count > updated.summary.count {
                updated.summary = summary
            }
            if !supplement.screenshots.isEmpty {
                updated.screenshots = supplement.screenshots
            }
            updated.supportedPlatforms = GamePlatforms.merge(
                updated.supportedPlatforms, supplement.supportedPlatforms
            )
            state = .loaded(updated)
            await GameInfoDiskCache.shared.save(updated, gameId: gameId, gameType: section.gameType)
        } catch {
            if (error as? URLError)?.code == .cancelled || error is CancellationError { return }
            if cached == nil {
                state = .failed(ErrorText.show(error, "加载游戏详情"))
            }
        }
    }

    private func detail(_ game: GameInfo, width: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if !noImages, let image = game.image {
                Button { openImage(image) } label: {
                    RemoteImage(url: image, fill: true, maxPixels: 500, category: .postImage)
                        .frame(width: max(0, width - 20), height: min(86, max(62, width * 0.48)))
                        .clipped()
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                }
                .buttonStyle(.plain)
                .frame(maxWidth: .infinity)
                .accessibilityLabel("全屏查看游戏头图")
            }

            if !noImages, !game.screenshots.isEmpty {
                screenshotGallery(game.screenshots, width: width)
            }

            Text(game.name.isEmpty ? section.name : game.name)
                .font(.headline)
                .lineLimit(3)
                .fixedSize(horizontal: false, vertical: true)

            if !game.score.isEmpty {
                Label(game.score, systemImage: "star.fill")
                    .font(.footnote)
                    .foregroundStyle(.yellow)
            }

            if !game.tags.isEmpty {
                Text(game.tags.joined(separator: " · "))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }

            let iconPlatforms = game.supportedPlatforms.filter(isRecognizedPlatform)
            if !iconPlatforms.isEmpty {
                HStack(spacing: 8) {
                    ForEach(Array(iconPlatforms.enumerated()), id: \.offset) { _, platform in
                        platformIcon(for: platform)
                            .accessibilityLabel(platform)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityElement(children: .contain)
                .accessibilityLabel("支持平台")
            }

            ForEach(game.facts) { fact in
                HStack(alignment: .top, spacing: 4) {
                    Text(fact.label)
                        .foregroundStyle(.secondary)
                        .frame(width: 56, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(fact.value)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .font(.caption2)
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            VStack(alignment: .leading, spacing: 3) {
                Text("简介")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                if game.summary.isEmpty {
                    Text("暂无简介")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                } else {
                    Text(game.summary)
                        .font(.caption2)
                        .lineLimit(nil)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            if section.isGame {
                Text("向左滑动查看游戏分区帖子 ›")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
            }
            if debugMode {
                Text(game.debug)
                    .font(.system(size: 9))
                    .foregroundStyle(.secondary)
                    .lineLimit(4)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .frame(width: width, alignment: .leading)
    }

    private func screenshotGallery(_ images: [URL], width: CGFloat) -> some View {
        let index = min(screenshotSelection, images.count - 1)
        let image = images[index]
        return VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 5) {
                Text("游戏画面")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)
                Text("\(index + 1)/\(images.count)")
                    .font(.system(size: 9, weight: .medium))
                    .foregroundStyle(.secondary)
                if images.count > 1 {
                    galleryArrow("chevron.left", label: "上一张") {
                        withAnimation(.easeInOut(duration: 0.18)) {
                            screenshotSelection = (index + images.count - 1) % images.count
                        }
                    }
                    galleryArrow("chevron.right", label: "下一张") {
                        withAnimation(.easeInOut(duration: 0.18)) {
                            screenshotSelection = (index + 1) % images.count
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            RemoteImage(url: image, fill: true, maxPixels: 500, category: .postImage)
                .frame(width: max(0, width - 20), height: min(100, max(64, width * 0.48)))
                .clipped()
                .clipShape(RoundedRectangle(cornerRadius: 7))
                .contentShape(Rectangle())
                .onTapGesture { openImage(image) }
            .highPriorityGesture(
                DragGesture(minimumDistance: 14)
                    .onEnded { value in
                        guard images.count > 1,
                              abs(value.translation.width) > abs(value.translation.height) else { return }
                        withAnimation(.easeInOut(duration: 0.18)) {
                            screenshotSelection = value.translation.width < 0
                                ? (index + 1) % images.count
                                : (index + images.count - 1) % images.count
                        }
                    }
            )
            .accessibilityLabel("左右滑动浏览游戏画面，点按全屏查看")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func galleryArrow(_ symbol: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 24, height: 28)
                .background(.black.opacity(0.58), in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    @ViewBuilder
    private func platformIcon(for platform: String) -> some View {
        let value = platform.lowercased()
        if value.contains("playstation") || ["ps2", "ps3", "ps4", "ps5"].contains(value) {
            Image("PlatformPlayStation")
                .resizable()
                .renderingMode(.template)
                .foregroundStyle(.primary)
                .frame(width: 15, height: 15)
        } else if value.contains("steam") {
            Image("PlatformSteam")
                .resizable()
                .renderingMode(.template)
                .foregroundStyle(.primary)
                .frame(width: 15, height: 15)
        } else if value.contains("xbox") {
            Image("PlatformXbox")
                .resizable()
                .renderingMode(.template)
                .foregroundStyle(.primary)
                .frame(width: 15, height: 15)
        } else if value.contains("epic") {
            Image("PlatformEpic")
                .resizable()
                .renderingMode(.template)
                .foregroundStyle(.primary)
                .frame(width: 15, height: 15)
        } else if value.contains("switch") || value.contains("nintendo") {
            Image("PlatformSwitch")
                .resizable()
                .renderingMode(.template)
                .foregroundStyle(.primary)
                .frame(width: 15, height: 15)
        } else if value.contains("rockstar") || value == "r星" || value == "r*" {
            Image("PlatformRockstar")
                .resizable()
                .renderingMode(.template)
                .foregroundStyle(.white)
                .frame(width: 15, height: 15)
        } else if value.contains("windows") || ["win", "win7", "win8", "win10", "win11"].contains(value) {
            Image("PlatformWindows")
                .resizable()
                .frame(width: 15, height: 15)
        } else {
            EmptyView()
        }
    }

    private func isRecognizedPlatform(_ platform: String) -> Bool {
        let value = platform.lowercased()
        return value.contains("playstation") || ["ps2", "ps3", "ps4", "ps5"].contains(value)
            || value.contains("steam") || value.contains("xbox") || value.contains("epic")
            || value.contains("switch") || value.contains("nintendo")
            || value.contains("rockstar") || value == "r星" || value == "r*"
            || value.contains("windows") || ["win", "win7", "win8", "win10", "win11"].contains(value)
    }
}
