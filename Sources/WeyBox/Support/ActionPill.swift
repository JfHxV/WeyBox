import SwiftUI

/// 帖子页和评论详情页共用的「点赞 / 收藏 / 回复」按钮外观：图标 + 文字，圆角底色，激活时变色
struct ActionPill: View {
    let icon: String
    let text: String
    var active = false
    var color: Color = .orange

    var body: some View {
        Label(text, systemImage: icon)
            .font(.footnote)
            .lineLimit(1)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
            .background(active ? color.opacity(0.35) : Color.gray.opacity(0.25), in: RoundedRectangle(cornerRadius: 10))
            .foregroundStyle(active ? color : Color.primary)
    }
}
