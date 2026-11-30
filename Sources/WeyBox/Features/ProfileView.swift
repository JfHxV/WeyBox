import SwiftUI
import Combine

/// 当前登录用户的资料：个人信息页、游戏页的全量刷新都会通过它刷新用户信息
final class ProfileStore: ObservableObject {
    static let shared = ProfileStore()
    @Published private(set) var profile: UserProfile?
    @Published private(set) var isLoading = false
    @Published private(set) var errorText: String?

    private let avatarKey = "weybox.userAvatarURL"
    private init() {}

    @MainActor
    func refresh() async {
        guard AuthStore.shared.isLoggedIn, !isLoading else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            let p = try await WeyboxAPI.shared.fetchProfile()
            // 头像换了：旧头像从本地缓存里删掉。用户自己的头像缓存不会被全量刷新清除，只在这里更新。
            let newURL = p.avatar?.absoluteString ?? ""
            if UserDefaults.standard.string(forKey: avatarKey) != newURL {
                await DiskImageCache.shared.clear(.userAvatar)
                UserDefaults.standard.set(newURL, forKey: avatarKey)
            }
            profile = p
            errorText = nil
        } catch {
            if (error as? URLError)?.code == .cancelled || error is CancellationError { return }
            errorText = ErrorText.show(error, "加载个人信息")
        }
    }

    @MainActor
    func clear() async {
        profile = nil
        errorText = nil
        UserDefaults.standard.removeObject(forKey: avatarKey)
        await DiskImageCache.shared.clear(.userAvatar)
    }
}

/// 第四页：个人信息卡片（点进去是二级页面）+ 设置入口
struct ProfileView: View {
    @AppStorage("debugMode") private var debugMode = false
    @ObservedObject private var auth = AuthStore.shared
    @ObservedObject private var store = ProfileStore.shared
    @ObservedObject private var ipStore = IPStore.shared

    var body: some View {
        List {
            if auth.isLoggedIn {
                Section { profileEntry }
            } else {
                Section {
                    NavigationLink("登录小黑盒") { LoginView() }
                }
            }

            Section {
                NavigationLink {
                    SettingsView()
                } label: {
                    Label("设置", systemImage: "gearshape")
                }
            }
        }
        .navigationTitle("个人信息")
        .refreshable { await refreshAll() }
        .onAppear { Task { await loadIfNeeded() } }
        .onChange(of: auth.isLoggedIn) { loggedIn in
            Task {
                if loggedIn { await refreshAll() } else { await store.clear() }
            }
        }
    }

    private func loadIfNeeded() async {
        guard auth.isLoggedIn else { return }
        if store.profile == nil { await store.refresh() }
        if ipStore.ip == nil { await ipStore.refresh() }
    }

    private func refreshAll() async {
        await store.refresh()
        await ipStore.refresh()
    }

    @ViewBuilder
    private var profileEntry: some View {
        if let p = store.profile {
            NavigationLink {
                ProfileDetailView(profile: p)
            } label: {
                ProfileCard(profile: p, showDebug: debugMode)
            }
            // 卡片背景在最上方和最下方各多延伸一点
            .listRowBackground(
                RoundedRectangle(cornerRadius: 12)
                    .fill(Color.gray.opacity(0.2))
                    .padding(.vertical, -6)
            )
        } else if store.isLoading {
            ProgressView().frame(maxWidth: .infinity)
        } else if let e = store.errorText {
            VStack(spacing: 6) {
                Text(e).font(.footnote).foregroundStyle(.red)
                Button("重试") { Task { await refreshAll() } }
            }
        } else {
            ProgressView().frame(maxWidth: .infinity)
        }
    }
}

/// 个人信息卡片：头像、昵称、等级、粉丝 / 关注 / 获赞 / 收藏、当前 IP
struct ProfileCard: View {
    let profile: UserProfile
    var showDebug = false
    @AppStorage("noImages") private var noImages = false

    var body: some View {
        VStack(spacing: 6) {
            if noImages {
                Image(systemName: "person.crop.circle").font(.largeTitle).foregroundStyle(.secondary)
            } else {
                AvatarView(avatar: profile.avatar)
            }
            HStack(spacing: 4) {
                Text(profile.nickname).font(.headline).lineLimit(1)
                if profile.level > 0 {
                    Text("Lv.\(profile.level)").font(.caption2).foregroundStyle(.orange)
                }
            }
            StatsRow(fans: profile.fans, follows: profile.follows, likes: profile.likes, favours: profile.favours)
            IPLine(location: profile.ipLocation)
            if showDebug && !profile.debug.isEmpty {
                Text(profile.debug).font(.system(size: 9)).foregroundStyle(.secondary).lineLimit(5)
            }
        }
        .frame(maxWidth: .infinity)
    }
}

/// 当前用户的圆形头像（缓存在本地，全量刷新不会清除）
struct AvatarView: View {
    let avatar: URL?
    var size: CGFloat = 52
    @AppStorage("debugMode") private var debugMode = false
    @State private var error: String?

    var body: some View {
        VStack(spacing: 2) {
            RemoteImage(url: avatar, fill: true, maxPixels: 200, category: .userAvatar, onError: { error = $0 })
                .frame(width: size, height: size)
                .clipShape(Circle())
            if debugMode, let e = error {
                Text("头像加载失败：\(e)").font(.system(size: 9)).foregroundStyle(.red)
            }
        }
    }
}

struct StatsRow: View {
    let fans: Int
    let follows: Int
    let likes: Int
    let favours: Int

    var body: some View {
        HStack(spacing: 0) {
            stat("粉丝", fans)
            stat("关注", follows)
            stat("获赞", likes)
            stat("收藏", favours)
        }
    }

    private func stat(_ title: String, _ n: Int) -> some View {
        VStack(spacing: 1) {
            Text(format(n)).font(.system(size: 13, weight: .bold)).lineLimit(1).minimumScaleFactor(0.7)
            Text(title).font(.system(size: 10)).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
    }

    private func format(_ n: Int) -> String {
        n >= 10000 ? String(format: "%.1f万", Double(n) / 10000) : "\(n)"
    }
}

/// 当前 IP（向第三方 IP 查询服务取，只显示、不保存）+ 服务器返回的 IP 属地
struct IPLine: View {
    let location: String
    @ObservedObject private var ipStore = IPStore.shared

    var body: some View {
        let text = [ipStore.ip.map { "IP \($0)" }, location.isEmpty ? nil : location]
            .compactMap { $0 }
            .joined(separator: " · ")
        if !text.isEmpty {
            Text(text)
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .multilineTextAlignment(.center)
        }
    }
}

/// 二级页面：把上一页的信息再展示一遍，等级换成官方铭牌，下面是关注 / 粉丝 / 收藏 / 历史记录的入口
struct ProfileDetailView: View {
    let profile: UserProfile
    @AppStorage("debugMode") private var debugMode = false
    @AppStorage("noImages") private var noImages = false

    var body: some View {
        ScrollView {
            VStack(spacing: 8) {
                if noImages {
                    Image(systemName: "person.crop.circle").font(.largeTitle).foregroundStyle(.secondary)
                } else {
                    AvatarView(avatar: profile.avatar, size: 60)
                }
                Text(profile.nickname).font(.headline).lineLimit(1)
                NameplateView(url: profile.nameplate, level: profile.level)

                StatsRow(fans: profile.fans, follows: profile.follows, likes: profile.likes, favours: profile.favours)
                IPLine(location: profile.ipLocation)

                if debugMode && !profile.debug.isEmpty {
                    Text(profile.debug).font(.system(size: 9)).foregroundStyle(.secondary)
                }

                NavigationLink { UserListView(kind: .following) } label: {
                    Label("查看关注", systemImage: "person.badge.plus")
                }
                NavigationLink { UserListView(kind: .followers) } label: {
                    Label("查看粉丝", systemImage: "person.2")
                }
                NavigationLink { FavouritesView() } label: {
                    Label("查看收藏", systemImage: "star")
                }
                NavigationLink { HistoryView() } label: {
                    Label("查看历史记录", systemImage: "clock")
                }
            }
            .padding(.horizontal, 4)
        }
        .navigationTitle("个人信息")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// 官方铭牌（动态）。找不到铭牌图片时退回到「Lv.N」文字。
struct NameplateView: View {
    let url: URL?
    let level: Int
    @AppStorage("noImages") private var noImages = false

    var body: some View {
        if let url, !noImages {
            RemoteImage(url: url, fill: false, maxPixels: nil, animated: true, category: .userAvatar)
                .frame(height: 36)
        } else if level > 0 {
            Text("Lv.\(level)").font(.caption.bold()).foregroundStyle(.orange)
        }
    }
}
