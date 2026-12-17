import SwiftUI
import Combine

/// 通用的「分页加载列表」视图模型：分区帖子、收藏、历史、关注 / 粉丝都用它。
/// fetch 返回 (本页解析出的条目, 服务器本页返回的条目总数)；offset 按「服务器返回的条目总数」累加。
@MainActor
final class PagedViewModel<Item: Identifiable>: ObservableObject where Item.ID: Hashable {
    @Published private(set) var items: [Item] = []
    @Published private(set) var isLoading = false
    @Published private(set) var reachedEnd = false
    @Published private(set) var hasLoaded = false
    @Published private(set) var errorText: String?

    private var offset = 0
    private let what: String
    private let fetch: (Int) async throws -> (items: [Item], rawCount: Int)

    init(what: String, fetch: @escaping (Int) async throws -> (items: [Item], rawCount: Int)) {
        self.what = what
        self.fetch = fetch
    }

    func start() { if !hasLoaded && !isLoading { loadMore() } }
    func loadMore() { Task { await load() } }

    func loadMoreIfNeeded(current: Item) {
        guard current.id == items.last?.id else { return }
        loadMore()
    }

    @discardableResult
    func reload() async -> Bool {
        guard !isLoading else { return false }
        let previousItems = items
        let previousOffset = offset
        let previousReachedEnd = reachedEnd
        items = []
        offset = 0
        reachedEnd = false
        errorText = nil
        hasLoaded = false
        await load()
        let succeeded = errorText == nil
        if !succeeded {
            items = previousItems
            offset = previousOffset
            reachedEnd = previousReachedEnd
        }
        return succeeded
    }

    private func load() async {
        guard !isLoading, !reachedEnd else { return }
        isLoading = true
        errorText = nil
        defer {
            isLoading = false
            hasLoaded = true
        }
        do {
            // 一页里可能全是非目标条目（游戏 / 话题等）：最多连续再翻 3 页，免得列表看起来「卡住」
            for _ in 0..<3 {
                let (found, raw) = try await fetch(offset)
                if raw == 0 {
                    reachedEnd = true
                    return
                }
                offset += raw
                let existing = Set(items.map(\.id))
                let fresh = found.filter { !existing.contains($0.id) }
                items += fresh
                if !fresh.isEmpty { return }
            }
        } catch {
            errorText = ErrorText.show(error, "加载\(what)")
        }
    }
}

struct PagedList<Item: Identifiable, Header: View, Row: View>: View where Item.ID: Hashable {
    @ObservedObject var vm: PagedViewModel<Item>
    let emptyText: String
    let header: Header
    let row: (Item) -> Row
    private var fullRefreshHook: (() async -> Void)?

    /// 全量刷新（清空并重新获取）之后额外要做的事，比如清缓存、刷新用户信息
    func onFullRefresh(_ hook: @escaping () async -> Void) -> Self {
        var copy = self
        copy.fullRefreshHook = hook
        return copy
    }

    private func fullRefresh() async {
        guard await vm.reload() else { return }
        await fullRefreshHook?()
    }

    init(vm: PagedViewModel<Item>, emptyText: String,
         @ViewBuilder header: () -> Header,
         @ViewBuilder row: @escaping (Item) -> Row) {
        self.vm = vm
        self.emptyText = emptyText
        self.header = header()
        self.row = row
    }

    var body: some View {
        List {
            header

            ForEach(vm.items) { item in
                row(item).onAppear { vm.loadMoreIfNeeded(current: item) }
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
            if vm.hasLoaded && !vm.isLoading && vm.errorText == nil && vm.items.isEmpty {
                Text(emptyText).font(.footnote).foregroundStyle(.secondary).frame(maxWidth: .infinity)
            } else if vm.reachedEnd && !vm.items.isEmpty {
                Text("— 到底了 —").font(.caption2).foregroundStyle(.secondary).frame(maxWidth: .infinity)
            }
        }
        .refreshable { await fullRefresh() }
        .listStyle(.plain)
        .contentMargins(.top, 0, for: .scrollContent)
        .onAppear { vm.start() }
    }
}

extension PagedList where Header == EmptyView {
    init(vm: PagedViewModel<Item>, emptyText: String, @ViewBuilder row: @escaping (Item) -> Row) {
        self.init(vm: vm, emptyText: emptyText, header: { EmptyView() }, row: row)
    }
}
