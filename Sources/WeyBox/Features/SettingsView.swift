import SwiftUI
import Combine

/// 设置（从「个人信息」页的「设置」进入）
struct SettingsView: View {
    @AppStorage("noImages") private var noImages = false
    @AppStorage("showPreview") private var showPreview = true
    @AppStorage(CacheManager.autoClearKey) private var autoClear = true
    @AppStorage(CacheManager.prefetchKey) private var prefetch = true
    @AppStorage(ErrorText.debugKey) private var debugMode = false
    @ObservedObject private var auth = AuthStore.shared
    @StateObject private var emojiExport = EmojiExportModel()

    @State private var confirmWipe = false
    @State private var cacheSize = "…"
    @State private var cacheCleared = false

    var body: some View {
        List {
            Section("显示") {
                Toggle("无图模式", isOn: $noImages)
                Toggle("图片预览", isOn: $showPreview)
                    .disabled(noImages)
            }

            Section("搜索") {
                NavigationLink("搜索") { SearchSettingsView() }
            }

            Section("缓存") {
                Toggle("预加载帖子", isOn: $prefetch)
                Toggle("自动清除缓存", isOn: $autoClear)
                Text("开启后，每次全量刷新完会按「帖子图片 → 作者头像 → 帖子内容 → 评论」的顺序清除缓存，自己的头像不会清除；关闭则不清除。")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                Button(cacheCleared ? "已清除" : "清除缓存（\(cacheSize)）") {
                    Task {
                        await DataCleaner.clearCaches()
                        cacheCleared = true
                        cacheSize = await CacheManager.sizeText()
                    }
                }
            }

            Section("隐私与数据") {
                NavigationLink("隐私政策") { PrivacyPolicyView() }
                Button("清除全部本地数据", role: .destructive) { confirmWipe = true }
            }

            Section("调试") {
                Toggle("Debug 模式", isOn: $debugMode)
                Text("开启：出错时显示详细原因；关闭：只显示「xx出错」，请联系开发者。")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                if debugMode {
                    Button(emojiExport.isRunning ? "导出中…" : "导出新表情（控制台）") {
                        Task { await emojiExport.run() }
                    }
                    .disabled(emojiExport.isRunning)
                    if !emojiExport.status.isEmpty {
                        Text(emojiExport.status).font(.system(size: 10)).foregroundStyle(.secondary)
                    }
                }
            }

            if auth.isLoggedIn {
                Section("账号") {
                    Button("退出登录", role: .destructive) {
                        auth.logout()
                        Task { await DataCleaner.clearCaches() }
                    }
                }
            }

            Section {
                Text("WeyBox for Apple Watch\n非官方小黑盒客户端\n联系开发者：\(AppInfo.contactEmail)")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .navigationTitle("设置")
        .confirmationDialog("清除登录凭据、设置和缓存？", isPresented: $confirmWipe, titleVisibility: .visible) {
            Button("清除并退出登录", role: .destructive) {
                Task { await DataCleaner.wipeAll() }
            }
            Button("取消", role: .cancel) {}
        }
        .task { cacheSize = await CacheManager.sizeText() }
    }
}

/// 设置 › 搜索：保留几条搜索记录（2 / 5 / 10），一键清除，或者逐条清除（向左滑动某一条）
struct SearchSettingsView: View {
    @ObservedObject private var history = SearchHistory.shared
    @State private var confirmClear = false

    var body: some View {
        List {
            Picker("保留个数", selection: Binding(get: { history.limit }, set: { history.setLimit($0) })) {
                ForEach(SearchHistory.keepOptions, id: \.self) { n in
                    Text("\(n)").tag(n)
                }
            }

            Section("搜索记录（向左滑动可删除某一条）") {
                if history.items.isEmpty {
                    Text("暂无记录").font(.footnote).foregroundStyle(.secondary)
                }
                ForEach(history.items, id: \.self) { term in
                    Text(term)
                        .font(.footnote)
                        .lineLimit(1)
                        .swipeActions {
                            Button(role: .destructive) { history.remove(term) } label: {
                                Label("删除", systemImage: "trash")
                            }
                        }
                }
            }

            Button("一键清除全部记录", role: .destructive) { confirmClear = true }
                .disabled(history.items.isEmpty)
        }
        .navigationTitle("搜索")
        .confirmationDialog("清除全部搜索记录？", isPresented: $confirmClear, titleVisibility: .visible) {
            Button("清除", role: .destructive) { history.clear() }
            Button("取消", role: .cancel) {}
        }
    }
}

/// 开发者工具（Debug 模式下才出现）：把「在线表情库里有、EmojiMap 里还没有」的表情打印到 Xcode 控制台，
/// 复制进 EmojiMap.swift 即可。App 运行时不会用在线数据更新表情。
@MainActor
final class EmojiExportModel: ObservableObject {
    @Published var status = ""
    @Published var isRunning = false

    func run() async {
        isRunning = true
        defer { isRunning = false }
        do {
            let online = try await WeyboxAPI.shared.fetchEmojiList()
            let missing = online.filter { EmojiMap.urls[$0.key] == nil }.sorted { $0.key < $1.key }
            print("// ===== 新表情：复制到 EmojiMap.urls 里（共 \(missing.count) 条）=====")
            for (code, url) in missing {
                print("        \"\(code)\": \"\(url)\",")
            }
            print("// ===== 结束 =====")
            status = "在线 \(online.count) 个，EmojiMap 里缺 \(missing.count) 个，已打印到 Xcode 控制台"
        } catch {
            status = ErrorText.show(error, "导出新表情")
        }
    }
}
