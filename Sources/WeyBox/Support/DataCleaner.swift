import Foundation

/// 清理本机数据
enum DataCleaner {
    /// 设置里的「清除缓存」：全部缓存（图片、头像、帖子内容、评论、表情图），包括自己的头像
    static func clearCaches() async {
        await CacheManager.clearAll()
    }

    /// 退出登录并删除本机上的全部数据：登录凭据、设置、搜索记录、设备 ID、缓存
    @MainActor
    static func wipeAll() async {
        AuthStore.shared.logout()
        let keys = ["noImages", "showPreview", "loginSkipped", "weybox.deviceId", "heywear.deviceId",
                    "weybox.networkPrimed", "weybox.emojiExtra", "weybox.emojiFetchedAt", "weybox.userAvatarURL",
                    CacheManager.autoClearKey, CacheManager.prefetchKey, ErrorText.debugKey]
        for key in keys { UserDefaults.standard.removeObject(forKey: key) }
        SearchHistory.shared.reset()
        SearchContext.shared.term = ""
        await ProfileStore.shared.clear()
        await clearCaches()
    }
}
