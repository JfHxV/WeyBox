# WeyBox for Apple Watch

[English](README.en.md) · 简体中文

小黑盒（Heybox）的**非官方** Apple Watch 客户端，SwiftUI 编写，仅需一块 Apple Watch（watchOS 9+），不依赖 iPhone App。


> ⚠️ 本项目与小黑盒官方无关，使用的是小黑盒**网页端的私有接口**，可能违反其服务条款，账号有被限制的风险，接口也随时可能变动。请自行评估风险，并控制请求频率。详见 [免责声明](#免责声明)。

## 功能

左右滑动在五个页面之间切换：

| 页面 | 内容 |
|---|---|
| 负一页 | **搜索**：搜索框、最近搜索（保留 2 / 5 / 10 条，可逐条或一键清除）、热门搜索 |
| 第一页 | **动态**：无限下滑；在列表顶部继续下拉 = 全量刷新（清空并重新获取全部帖子） |
| 第二页 | **游戏**：搜索过关键词就显示「相关游戏」，否则显示分区目录；同样支持全量刷新（并刷新用户信息） |
| 第三页 | **我的消息**：回复我的 / 赞与收藏 / 综合 |
| 第四页 | **个人信息**：头像、粉丝 / 关注 / 获赞 / 收藏、当前 IP；点进去是二级页面（官方铭牌 + 查看关注 / 粉丝 / 收藏 / 历史记录），另有设置入口 |

帖子详情也是左右两页：**第一页正文**（分区入口、图片、表情），**第二页点赞 / 收藏 / 评论**。点分区进入该分区的帖子；游戏分区在左边多一页「游戏详情」（负一页）。
评论里每条评论和它的子评论是同一个组件，点进去可以看全部回复、点赞、回复。

其他：

- 图片全屏查看（点按放大、表冠缩放、拖动，GIF 会播放）；手表解不了的 WebP 会让图床转成 PNG。
- 小黑盒 cube / heygirl 表情内联显示，和文字对齐；表情全部写在 `EmojiMap.swift` 里（不在线更新）。
- 扫码登录（手表显示二维码，用手机小黑盒扫）；「暂不登录」会先确认。
- 缓存：帖子图片、作者头像、你自己的头像存在本地；Feed 加载后在后台预获取前几篇帖子的内容、图片和评论；
  设置里可以「清除缓存」，也可以开启「自动清除缓存」——每次全量刷新后按「帖子图片 → 作者头像 → 帖子内容 → 评论」的顺序清除（自己的头像不清除）。
- 设置：无图模式、图片预览、搜索记录管理、预加载、自动清除缓存、隐私政策、Debug 模式（开：显示详细错误原因；关：只显示「xx出错」并提示联系开发者）、退出登录。
- 安全：凭据存 Keychain、Cookie 只发给官方 API 主机、输入限长、发评论限速，见 [SECURITY.md](SECURITY.md)。

不做 / 暂未做：发评论（缺网页端的 `_rnd` 签名，会返回「缺失参数」）、手机验证码登录、签到（App 专用接口，签名依赖 App 原生库）、视频播放、发图。
带「推测」标记的接口（分区帖子、游戏详情、消息、关注 / 粉丝 / 收藏 / 历史、热门搜索……）的参数和返回结构没有官方文档，见 [docs/API.md](docs/API.md)；
打开设置里的 Debug 模式可以看到详细的报错和字段名。

## 构建

要求：macOS、Xcode 15+、watchOS 9.0+ 的模拟器或真机。

### 方式 A：XcodeGen（推荐）

```bash
brew install xcodegen
xcodegen generate          # 生成 WeyBox.xcodeproj
open WeyBox.xcodeproj
```

真机运行请在 `project.yml` 里填入你的 `DEVELOPMENT_TEAM`，并把 `app.weybox` 换成你自己的 Bundle ID 前缀。

> `project.yml` 未经过作者的完整验证（见文件头注释）。若生成失败，请用方式 B。

### 方式 B：手动建工程

1. Xcode ▸ File ▸ New ▸ Project ▸ watchOS ▸ **App**，Product Name 填 `WeyBox`，选 **Watch-only App**。
2. 删掉模板自带的 `ContentView.swift` 和 `*App.swift`。
3. 把 `Sources/WeyBox/` 下的全部 `.swift` 拖进工程（勾选 Copy items、watch target）。
4. 把 `Resources/PrivacyInfo.xcprivacy` 也加入 target。
5. Deployment Target 设为 watchOS 9.0，Target ▸ General ▸ Display Name 填 `WeyBox`，运行。

## 联网权限

watchOS / iOS **没有「申请网络权限」的 API**：系统会在 App 第一次联网时按需弹出网络授权提示。
所以首次启动时，App 会主动对官方 API 主机发一个不含任何账号信息的 HEAD 请求，让提示在一开始出现；之后用 `NWPathMonitor` 监听网络，没网时第一页会提示检查手表的 Wi-Fi / iPhone 连接。

## 常见问题

**提示「TLS 握手失败」/「服务器证书不被信任」**

1. 检查手表和 iPhone 的日期时间是否设为自动。
2. 手表走 iPhone 联网时，关闭 iPhone 上的 VPN、代理和会拦截 HTTPS 的广告过滤 App；或者改连 Wi-Fi 再试。
3. 换一个网络（比如手机热点）；重启手表。
4. 仍然失败：提 issue 时带上界面上显示的错误码和主机名（形如 `（-1200/-9836，api.xiaoheihe.cn）`），**不要贴 Cookie**。

## 目录结构

```
Sources/WeyBox/
├── App/        入口与根视图（五页：搜索 ⇄ 动态 ⇄ 游戏 ⇄ 消息 ⇄ 个人信息）
├── API/        小黑盒接口、hkey 签名、登录态（Keychain）、数据模型
├── Features/   各页面：搜索、动态、帖子详情、评论、分区 / 游戏、消息、个人信息、设置、登录、隐私政策
└── Support/    HTML 解析、表情、图片加载与本地缓存、预获取、分页列表、错误展示、二维码编码
Resources/      PrivacyInfo.xcprivacy
tools/          hkey 签名与二维码编码器的 Python 参考实现
tests/          针对 tools/ 的单元测试（含真实抓包的签名向量）
docs/           架构与接口文档
```

更多见 [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md)。

## 测试

手表 App 没有单元测试目标；hkey 签名与二维码编码器由 Python 参考实现验证（签名用真实抓包向量，二维码用 OpenCV 解码），Swift 版是对它们的逐行移植：

Debug 运行时，`WeyboxSigner.selfTest()` 也会在启动时自检，失败会在控制台打印警告。

```bash
pip install -r requirements-dev.txt
python -m unittest discover -s tests -v
```

## 贡献

欢迎 issue 和 PR，先读 [CONTRIBUTING.md](CONTRIBUTING.md)。**抓包资料请先脱敏**（不要贴 Cookie、令牌、用户 ID）。

本项目**不接受**：绕过验证码 / 人机验证、自动签到或批量刷量、规避风控的代码。

## 隐私与安全

- 隐私政策：[PRIVACY.md](PRIVACY.md)（内容由 Claude 生成，公开发布前请自行审阅）
- 漏洞报告：[SECURITY.md](SECURITY.md)

## 致谢

- 内置表情表整理自作者早期的 Wear OS 版项目；新增表情用「设置 › Debug 模式 › 导出新表情」从在线表情库导出，再抄进 `EmojiMap.swift`。
- 二维码编码器（`QRCode.swift` / `tools/qr_ref.py`）的整体结构参考了 [Project Nayuki 的 QR Code generator](https://www.nayuki.io/page/qr-code-generator-library)（MIT）。

## 免责声明

「小黑盒」「Heybox」及相关标识归其所有者所有。本项目是独立的第三方项目，未获官方授权或背书。作者不对使用本软件造成的任何后果（包括账号受限）负责。

## 许可证

[MIT](LICENSE)
