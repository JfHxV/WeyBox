import SwiftUI

/// 帖子页和评论详情页共用的「点赞 / 收藏 / 回复」按钮外观：图标 + 文字，圆角底色，激活时变色
struct ActionPill: View {
    let icon: String
    let text: String
    var active = false
    var color: Color = .orange
    /// 特殊分区（如黑神话：悟空）使用对应的 cube 表情代替点赞图标
    var emojiURL: URL? = nil

    var body: some View {
        Label {
            Text(text)
        } icon: {
            if let emojiURL {
                RemoteImage(url: emojiURL, fill: false, maxPixels: 48, placeholder: false, animated: false)
                    .frame(width: 16, height: 16)
                    .opacity(active ? 1 : 0.7)
            } else {
                Image(systemName: icon)
            }
        }
            .font(.footnote)
            .lineLimit(1)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
            .background(active ? color.opacity(0.35) : Color.gray.opacity(0.25), in: RoundedRectangle(cornerRadius: 10))
            .foregroundStyle(active ? color : Color.primary)
    }
}
