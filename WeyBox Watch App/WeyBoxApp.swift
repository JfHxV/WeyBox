import SwiftUI

@main
struct WeyBoxApp: App {
    init() {
        DataCleaner.clearLegacySocialData()
        UserDefaults.standard.register(defaults: [ErrorText.debugKey: false])
        #if DEBUG
        if !WeyboxSigner.selfTest() {
            print("⚠️ hkey 自检失败：请对照 tools/ref_hkey.py 检查 WeyboxSigner.swift")
        }
        #endif
    }

    var body: some Scene {
        WindowGroup { RootView() }
    }
}

/// 启动后直接进入主页面；需要登录时可从个人信息页扫码登录。
struct RootView: View {
    @State private var imageItem: ImageItem?
    @ObservedObject private var demo = ReviewDemoStore.shared

    var body: some View {
        VStack(spacing: 0) {
            MainPages()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .overlay(alignment: .topLeading) {
            if demo.isEnabled {
                ReviewDemoBanner()
                    .padding(.leading, 3)
                    .offset(y: -42)
            }
        }
        // 全屏看图统一在根视图弹出，所有页面通过 @Environment(\.openImage) 调用
        .environment(\.openImage, { url in imageItem = ImageItem(url: url) })
        .task { await NetworkMonitor.shared.requestAccessIfNeeded() }
        .task(id: demo.isEnabled) {
            guard !demo.isEnabled else { return }
            // 先让首屏完成绘制，再同步表情库；表情接口返回的数据量较大，不应占用实机启动阶段。
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            guard !Task.isCancelled, !demo.isEnabled else { return }
            // 版本迁移时强制重同步一次；后续每天自动检查，失败时保留内置与上次同步目录。
            let defaults = UserDefaults.standard
            let now = Date().timeIntervalSince1970
            let lastSync = defaults.double(forKey: "weybox.emojiSyncAt")
            let syncVersion = defaults.integer(forKey: "weybox.emojiSyncVersion")
            if syncVersion < 1 || now - lastSync > 86_400 {
                if let latest = try? await WeyboxAPI.shared.fetchEmojiList(), !latest.isEmpty {
                    EmojiCatalog.sync(latest)
                    await EmojiStore.shared.clear()
                    defaults.set(now, forKey: "weybox.emojiSyncAt")
                    defaults.set(1, forKey: "weybox.emojiSyncVersion")
                }
            }
        }
        .sheet(item: $imageItem) { item in
            NavigationStack { ImageViewer(url: item.url) }
        }
    }
}

/// 四个页面（左右滑动切换）：搜索 ｜ 动态 ｜ 游戏 ｜ 个人信息。
/// 未登录用户直接进入动态页；登录入口位于个人信息页。
struct MainPages: View {
    @State private var tab = 1          // 默认停在第一页（动态），搜索在它左边
    @State private var loadedTabs: Set<Int> = [1]
    @State private var navigationPath = NavigationPath()

    var body: some View {
        NavigationStack(path: $navigationPath) {
            TabView(selection: $tab) {
                if loadedTabs.contains(0) {
                    SearchPage().tag(0)
                } else {
                    Color.clear.tag(0)
                }
                FeedView().tag(1)
                if loadedTabs.contains(2) {
                    GamesView().tag(2)
                } else {
                    Color.clear.tag(2)
                }
                if loadedTabs.contains(3) {
                    ProfileView().tag(3)
                } else {
                    Color.clear.tag(3)
                }
            }
            .tabViewStyle(.page)
            .onChange(of: tab) { _, selected in loadedTabs.insert(selected) }
            .navigationDestination(for: HeyPost.self) { PostDetailView(post: $0) }
        }
    }
}
