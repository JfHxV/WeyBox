import Foundation

/// 清理本机数据
enum DataCleaner {
    /// 设置里的「清除缓存」：全部缓存（图片、头像、帖子内容、评论、表情图），包括自己的头像
    static func clearCaches() async {
        await CacheManager.clearAll()
    }

    /// 清除旧版本遗留的本地互动状态和登录跳过标记。
    static func clearLegacySocialData() {
        let keys = ["loginSkipped", "weybox.guest.favorites.v1", "weybox.guest.likedPosts.v1",
                    "weybox.guest.likedComments.v1", "weybox.guest.following.v1"]
        for key in keys { UserDefaults.standard.removeObject(forKey: key) }
    }

    /// 退出登录并删除本机上的全部数据：登录凭据、设置、搜索记录、设备 ID、缓存
    @MainActor
    static func wipeAll() async {
        await MainActor.run { LocalHistoryStore.shared.clear() }
        ReviewDemoStore.shared.resetAndDisable()
        AuthStore.shared.logout()
        let keys = ["noImages", "showPreview", "weybox.deviceId", "heywear.deviceId",
                    "weybox.networkPrimed", "weybox.emojiExtra", "weybox.emojiFetchedAt", "weybox.userAvatarURL",
                    "autoClearCache", "prefetchPosts", ErrorText.debugKey]
        for key in keys { UserDefaults.standard.removeObject(forKey: key) }
        clearLegacySocialData()
        SearchHistory.shared.reset()
        await ProfileStore.shared.clear()
        await clearCaches()
    }
}
