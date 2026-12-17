import Foundation

/// 分区名 → 对应的 cube 表情（例如分区“黑神话：悟空”→ cube_悟空）。
/// 只匹配表情名（去掉 cube_ 前缀）完整出现在分区名里、且不是通用情绪表情的情况。
enum SectionEmoji {
    private static let generic: Set<String> = [
        "微笑", "开心", "哭泣", "生气", "学习", "睡觉", "叹气", "摊手", "加油", "庆祝", "比心", "感动", "喜欢",
        "惊讶", "委屈", "滑稽", "打脸", "闭嘴", "晕", "酷", "困", "赞", "吐", "哇", "怒", "汗", "吓", "乖", "鹅",
        "小鸡", "良民", "窝囊", "凄凉", "沧桑", "蛋糕", "阳", "doge"
    ]

    static func url(for sections: [PostSection]) -> URL? {
        let table = EmojiCatalog.urls
        for section in sections {
            let name = section.name
            let hit = table.keys
                .filter { $0.hasPrefix("cube_") }
                .map { (key: $0, label: String($0.dropFirst(5))) }
                .filter { $0.label.count >= 2 && !generic.contains($0.label) && name.contains($0.label) }
                .max { $0.label.count < $1.label.count }
            if let hit, let value = table[hit.key], let url = httpsURL(value) { return url }
        }
        return nil
    }
}
