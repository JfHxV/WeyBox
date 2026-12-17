import SwiftUI

/// 隐私政策与数据安全说明。
struct PrivacyPolicyView: View {
    private struct PolicyItem: Identifiable {
        let title: String
        let body: String
        var id: String { title }
        init(_ title: String, _ body: String) { self.title = title; self.body = body }
    }

    private let sections: [PolicyItem] = [
        PolicyItem("关于本应用",
         "WeyBox 是第三方开发的非官方小黑盒客户端，与小黑盒官方无关。它通过小黑盒提供的网络接口读取公开内容及访问你的账号。使用非官方客户端可能不符合小黑盒的服务条款，请自行评估。\n本应用不收费、没有广告，也没有自己的业务服务器。开发者不会收到你在应用中查看的内容。"),
        PolicyItem("我们收集什么",
         "应用没有广告、统计分析或第三方 SDK。网络请求由手表直接发送给本政策列出的服务；服务方会按其政策处理请求数据。"),
        PolicyItem("保存在手表上的数据",
         "• 登录凭据（Cookie）：扫码登录成功后保存在手表钥匙串；仅限本设备使用，不同步到其他设备。\n• 设备标识符和设置：应用会生成随机设备 ID 并保存在手表本机；设置包括图片显示、Debug、搜索记录和浏览记录数量等。\n• 搜索记录和浏览记录：保存在本机，可在设置中管理或清除。\n• App Review 演示模式：示例帖子、评论、点赞、收藏和关注仅保存在本机；演示互动不使用账号 Cookie，也不会向服务器提交。结束演示模式会清除演示状态和演示评论图片。\n• 图片缓存：图片缓存上限为 325 MiB，达到上限后会优先删除较早使用的图片。游戏详情另有本地缓存。设置中的「清除缓存」可清除图片、头像、帖子内容、评论和游戏详情缓存。全量刷新成功时会清除旧帖子图片、作者头像、帖子内容和评论缓存；当前用户头像保留。\n• 保存图片：仅在你于全屏看图中点击“保存”时，才会请求相册写入权限，并把该图片写入系统相册；应用不会读取你的相册。"),
        PolicyItem("数据会发送给谁",
         "• 用户未登录时可以浏览和搜索公开内容；真实账号的点赞、收藏、关注和评论需要登录。演示模式的互动只保存在本机。浏览帖子、游戏和分区，以及搜索，会直接请求小黑盒 API（api.xiaoheihe.cn）；请求会带上设备 ID、搜索词或内容 ID，以及网络连接自动提供的 IP 地址。已登录时，账号操作会按接口需要携带登录 Cookie 并发送给小黑盒服务。\n• 「个人信息」页会向 api.ipify.org 查询当前公网 IP，仅用于界面显示，不保存在应用中。\n• 输入评论或搜索词时，使用 watchOS 自带的听写或涂鸦，由系统处理。"),
        PolicyItem("我们不会",
         "不读取位置、通讯录或健康数据，不使用广告标识符，也没有自建广告分析或跨应用跟踪系统；不会把你的数据用于盈利。网络请求仍会带设备 ID 与 IP 地址，并由相应服务方按其政策处理。"),
        PolicyItem("安全措施",
         "• 网络连接使用 HTTPS；API 请求只接受小黑盒 API 主机的响应，跨主机跳转会被拒绝。\n• 应用 Cookie 只发给小黑盒 API。保存 Cookie 前会校验格式，钥匙串写入失败时不会显示为已登录。\n• API 响应和图片大小有限制；图片缓存受 325 MiB 上限管理。\n• 评论发送有 15 秒间隔。日志不输出登录凭据；Debug 设置只控制错误信息在界面中的详细程度。"),
        PolicyItem("你的选择",
         "• 设置 › 退出登录：删除手表钥匙串中的登录凭据。\n• 设置 › 清除缓存：清除应用中的图片、头像、帖子内容、评论和游戏详情缓存。\n• 设置 › 搜索：管理搜索记录的保留个数，逐条或一键清除记录。\n• 设置 › 浏览记录：选择本地记录保留数量或清除全部记录。\n• 设置 › 清除全部本地数据：退出登录并删除应用中的设置、搜索记录、浏览记录、设备 ID 和缓存。\n• 删除本应用会清除它在手表上的全部数据。"),
        PolicyItem("联系与说明",
         "开发者联系方式：contact.jfx@icloud.com\n帖子详情的举报入口会向小黑盒获取举报原因；你确认提交后，帖子 ID、举报原因和补充说明将携带当前账号 Cookie 直接发送给小黑盒，由小黑盒审核处理。开发者不会接收举报内容；请勿在说明中提供密码等敏感信息。演示帖子不发送举报。\n本政策说明 WeyBox 自身的数据处理方式；小黑盒和其他服务如何处理数据，请查看对应服务方的隐私政策。")
    ]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                Text("最后更新：2026 年 12 月")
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
