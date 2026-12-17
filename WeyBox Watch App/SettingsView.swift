import SwiftUI
import Combine

/// 设置（从「个人信息」页的「设置」进入）
struct SettingsView: View {
    @AppStorage("noImages") private var noImages = false
    @AppStorage("showPreview") private var showPreview = true
    @AppStorage(ErrorText.debugKey) private var debugMode = false
    @ObservedObject private var auth = AuthStore.shared
    @ObservedObject private var demo = ReviewDemoStore.shared
    @StateObject private var emojiExport = EmojiExportModel()

    @State private var confirmWipe = false
    @State private var confirmLogout = false
    @State private var cacheSize = "…"
    @State private var cacheCleared = false
    @AppStorage("weybox.localHistoryLimit") private var historyLimit = 50
    @AppStorage("weybox.localHistoryCustomLimit") private var customHistoryLimit = 150
    @State private var syncingEmojis = false
    @State private var emojiSyncStatus = ""

    private var versionText: String {
        let info = Bundle.main.infoDictionary ?? [:]
        let version = info["CFBundleShortVersionString"] as? String ?? "未知"
        let build = info["CFBundleVersion"] as? String ?? "未知"
        return "版本 \(version) (\(build))"
    }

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
                Text("帖子内容会自动预加载。图片缓存上限为 325 MB，达到上限后自动删除最早使用的缓存。")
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

            Section("浏览记录") {
                Picker("最多保留", selection: Binding(
                    get: { historyLimit == 50 || historyLimit == 100 ? historyLimit : 0 },
                    set: { historyLimit = $0; LocalHistoryStore.shared.setLimit($0) }
                )) {
                    Text("50 条").tag(50)
                    Text("100 条").tag(100)
                    Text("自定义").tag(0)
                }
                if historyLimit == 0 {
                    Stepper("保留 \(customHistoryLimit) 条", value: Binding(
                        get: { customHistoryLimit },
                        set: { customHistoryLimit = $0; LocalHistoryStore.shared.setCustomLimit($0) }
                    ), in: 1...500, step: 10)
                }
                Button("清除本地浏览记录", role: .destructive) {
                    LocalHistoryStore.shared.clear()
                }
            }

            Section("表情包") {
                Button(syncingEmojis ? "正在同步…" : "立即同步最新表情") {
                    Task { await syncEmojis() }
                }
                .disabled(syncingEmojis || demo.isEnabled)
                Text(emojiSyncStatus.isEmpty ? "当前共 \(EmojiCatalog.builtInCount) 个表情" : emojiSyncStatus)
                    .font(.system(size: 10)).foregroundStyle(.secondary)
            }

            Section("App Review 演示模式") {
                if demo.isEnabled {
                    Text("已开启。帖子、评论、关注和收藏均使用本地示例数据；演示互动不使用账号凭据，也不会提交到服务器。")
                        .font(.system(size: 10)).foregroundStyle(.secondary)
                    Button("结束演示模式") { demo.setEnabled(false) }
                } else {
                    Button("开启完整演示模式") { demo.setEnabled(true) }
                    Text("审核者可免登录体验帖子、评论、点赞、收藏、关注、个人页、搜索和游戏分区。")
                        .font(.system(size: 10)).foregroundStyle(.secondary)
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
                    .disabled(emojiExport.isRunning || demo.isEnabled)
                    if !emojiExport.status.isEmpty {
                        Text(emojiExport.status).font(.system(size: 10)).foregroundStyle(.secondary)
                    }
                }
            }

            if auth.isLoggedIn {
                Section("账号") {
                    Button("退出登录", role: .destructive) { confirmLogout = true }
                }
            }

            Section {
                Text("WeyBox for Apple Watch\n非官方小黑盒客户端\n联系开发者：\(AppInfo.contactEmail)")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Text(versionText)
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
        .confirmationDialog("确认退出登录？", isPresented: $confirmLogout, titleVisibility: .visible) {
            Button("确认退出并清除缓存", role: .destructive) {
                auth.logout()
                Task { await DataCleaner.clearCaches() }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("退出后需要重新扫码登录。")
        }
        .task { cacheSize = await CacheManager.sizeText() }
    }

    @MainActor
    private func syncEmojis() async {
        syncingEmojis = true
        defer { syncingEmojis = false }
        do {
            let latest = try await WeyboxAPI.shared.fetchEmojiList()
            guard !latest.isEmpty else {
                emojiSyncStatus = "在线表情列表为空，稍后可重试"
                return
            }
            EmojiCatalog.sync(latest)
            await EmojiStore.shared.clear()
            UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: "weybox.emojiSyncAt")
            emojiSyncStatus = "已同步 \(latest.count) 个，当前共 \(EmojiCatalog.builtInCount) 个"
        } catch {
            emojiSyncStatus = ErrorText.show(error, "同步表情包")
        }
    }
}

/// 开发者工具（Debug 模式下才出现）：把「在线表情库里有、EmojiMap 里还没有」的表情打印到 Xcode 控制台，
/// 复制进 EmojiMap.swift 即可；在线同步入口在普通「表情包」设置中。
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
