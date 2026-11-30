import SwiftUI
import Combine

@main
struct WeyBoxApp: App {
    init() {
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

/// 首次启动先显示登录（可跳过）；登录或跳过后进入主页面。
struct RootView: View {
    @ObservedObject private var auth = AuthStore.shared
    @AppStorage("loginSkipped") private var skipped = false
    @State private var imageItem: ImageItem?

    var body: some View {
        Group {
            if auth.isLoggedIn || skipped {
                MainPages()
            } else {
                NavigationStack {
                    LoginView(onSkip: { skipped = true })
                }
            }
        }
        // 全屏看图统一在根视图弹出，所有页面通过 @Environment(\.openImage) 调用
        .environment(\.openImage, { url in imageItem = ImageItem(url: url) })
        .task {
            NetworkAccess.primeIfNeeded()           // 首次启动：主动联网一次，触发系统的联网授权提示
        }
        .sheet(item: $imageItem) { item in
            NavigationStack { ImageViewer(url: item.url) }
        }
    }
}

/// 五个页面（左右滑动切换）：负一页 搜索 ｜ 第一页 动态 ｜ 第二页 游戏 ｜ 第三页 我的消息 ｜ 第四页 个人信息
struct MainPages: View {
    @State private var tab = 1          // 默认停在第一页（动态），搜索在它左边

    var body: some View {
        NavigationStack {
            TabView(selection: $tab) {
                SearchPage().tag(0)
                FeedView().tag(1)
                GamesView().tag(2)
                MessagesView().tag(3)
                ProfileView().tag(4)
            }
            .tabViewStyle(.page)
            .navigationDestination(for: HeyPost.self) { PostDetailView(post: $0) }
            .navigationDestination(for: PostSection.self) { SectionView(section: $0) }
        }
    }
}
