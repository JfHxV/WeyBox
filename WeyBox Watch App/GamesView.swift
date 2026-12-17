import SwiftUI

/// 游戏页固定展示官网折扣游戏列表，与搜索关键词无关。
struct GamesView: View {
    @StateObject private var vm: PagedViewModel<GameCatalogItem>
    @ObservedObject private var demo = ReviewDemoStore.shared

    init() {
        _vm = StateObject(wrappedValue: PagedViewModel<GameCatalogItem>(what: "游戏列表") { offset in
            if ReviewDemoStore.shared.isEnabled {
                let items = ReviewDemoStore.shared.gameCatalog
                guard offset < items.count else { return ([], 0) }
                return ([items[offset]], 1)
            }
            let result = try await WeyboxAPI.shared.fetchGameCatalog(offset: offset)
            return (result.items, result.rawCount)
        })
    }

    var body: some View {
        PagedList(vm: vm, emptyText: "暂时没有折扣游戏", header: {
            Text("正在促销的游戏").font(.caption.bold())
        }, row: { game in
            NavigationLink {
                SectionView(section: game.section)
            } label: {
                GameCatalogRow(game: game)
            }
        })
        .onFullRefresh {
            await CacheManager.clearForRefresh()
            if !ReviewDemoStore.shared.isEnabled { await ProfileStore.shared.refresh() }
        }
        .navigationTitle("游戏")
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: demo.isEnabled) { _, _ in Task { await vm.reload() } }
    }
}

private struct GameCatalogRow: View {
    let game: GameCatalogItem
    @AppStorage("noImages") private var noImages = false

    private var currentPrice: String {
        game.info.facts.first(where: { $0.label == "当前价格" })?.value ?? "暂无价格信息"
    }

    private var priceStatus: String? {
        game.info.facts.first(where: { $0.label == "价格状态" })?.value
    }

    var body: some View {
        HStack(spacing: 7) {
            if !noImages {
                RemoteImage(url: game.info.image, fill: true, maxPixels: 180, category: .postImage)
                    .frame(width: 60, height: 34)
                    .clipShape(RoundedRectangle(cornerRadius: 5))
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(game.info.name)
                    .font(.footnote.bold())
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 5) {
                    Text(currentPrice).font(.caption2.bold())
                    if let priceStatus {
                        Text(priceStatus)
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(priceStatus == "超史低" ? .orange : .green)
                    }
                }
                .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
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
