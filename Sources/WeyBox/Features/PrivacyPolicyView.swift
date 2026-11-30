import SwiftUI

/// 隐私政策与数据安全说明（内容由 Claude 生成）
struct PrivacyPolicyView: View {
    private struct PolicyItem: Identifiable {
        let title: String
        let body: String
        var id: String { title }
        init(_ title: String, _ body: String) { self.title = title; self.body = body }
    }

    private let sections: [PolicyItem] = [
        PolicyItem("关于本应用",
         "WeyBox 是第三方开发的非官方小黑盒客户端，与小黑盒官方（清枫（北京）科技有限公司）无关。它使用小黑盒网页端的接口访问你的账号，这可能不符合小黑盒的服务条款，账号有被限制的风险，请自行评估。\n本应用不会以此盈利：不收费、没有广告、不出售任何数据。"),
        PolicyItem("我们收集什么",
         "没有。本应用没有自己的服务器，开发者不会收集、存储或上传你的任何数据；没有广告、没有统计，也没有第三方 SDK。"),
        PolicyItem("保存在手表上的数据",
         "• 登录凭据（Cookie）：扫码登录后保存在系统钥匙串中，仅限本设备、首次解锁后可用，不会同步、不会进入备份。\n• 设备 ID：随机生成，用于请求小黑盒接口。\n• 设置项：无图模式、图片预览、预加载、自动清除缓存、Debug 模式、搜索记录保留个数等。\n• 搜索记录：最近搜索过的关键词，默认保留 5 条，可在设置 › 搜索里改成 2 / 5 / 10 条，也可以逐条删除或一键清除；只存在本机。\n• 缓存：浏览时取回的帖子图片、作者头像、你自己的头像，以及预先获取的帖子内容和评论。图片和头像保存在本机缓存目录；设置里可以随时清除，也可以开启「自动清除缓存」，每次全量刷新后自动清除（你自己的头像除外）。"),
        PolicyItem("数据会发送给谁",
         "• 浏览、搜索、点赞、收藏、评论、登录等操作，会直接发送到小黑盒服务器（api.xiaoheihe.cn），其中包含登录凭据、设备 ID、搜索关键词和你的 IP 地址，由小黑盒按其隐私政策处理。\n• 图片和表情从小黑盒的图片服务器加载，对方可以看到你的 IP 地址。\n• 「个人信息」页会向第三方 IP 查询服务（api.ipify.org）请求一次你当前的公网 IP，只用来在界面上显示，不会保存，也不会发给其他任何人。\n• 首次启动时会向 api.xiaoheihe.cn 发一次不含任何账号信息的空请求，用来触发系统的联网授权提示。\n• 输入评论或关键词时使用 watchOS 自带的听写或涂鸦，由系统处理。"),
        PolicyItem("我们不会",
         "不读取位置、通讯录、健康数据，不使用广告标识符，不做任何跟踪，也不会把你的数据用于盈利。"),
        PolicyItem("安全措施",
         "• 全程使用 HTTPS，只接受 https 地址的图片。\n• 登录凭据只会发给小黑盒 API 主机，不跟随跳转到其他域名。\n• 凭据写入前会检查格式，保存失败时不会显示为已登录。\n• 解析网页内容和图片时限制大小，避免异常数据拖垮应用。\n• 评论发送有 15 秒间隔，避免误触连发。\n• 日志中不包含登录凭据；Debug 模式只影响界面上是否显示详细的错误原因。"),
        PolicyItem("你的选择",
         "• 设置 › 退出登录：删除钥匙串中的登录凭据。\n• 设置 › 清除缓存：清除全部图片、头像、帖子内容和评论缓存。\n• 设置 › 搜索：管理搜索记录的保留个数，逐条或一键清除记录。\n• 设置 › 清除全部本地数据：退出登录并删除设置、搜索记录、设备 ID 和缓存。\n• 删除本应用会清除它在手表上的全部数据。"),
        PolicyItem("联系与说明",
         "开发者联系方式：contact.jfx@icloud.com\n本说明由 Claude（Anthropic 的 AI 助手）生成，仅供参考，不构成法律意见。")
    ]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                Text("内容由 Claude 生成 · 2026 年 11 月")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)

                ForEach(sections) { section in
                    VStack(alignment: .leading, spacing: 3) {
                        Text(section.title).font(.footnote.bold())
                        Text(section.body).font(.caption2).foregroundStyle(.secondary)
                    }
                }
            }
            .padding(.horizontal, 4)
        }
        .navigationTitle("隐私政策")
    }
}
