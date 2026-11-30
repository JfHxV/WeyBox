# 架构说明

## 分层

```
Features（SwiftUI 页面 + ViewModel）
      │
API（WeyboxAPI：请求 / 解析；WeyboxSigner：签名接口；AuthStore：登录态）
      │
Support（HTML 解析、表情、图片加载、二维码）
```

- **没有第三方依赖**，只用系统框架：SwiftUI、Foundation、CryptoKit（MD5）、Security（Keychain）、UIKit（仅 `UIImage`）。
- ViewModel 是 `@MainActor final class … : ObservableObject`，网络请求用 `async/await`。

## 页面与导航

`WeyBoxApp` → `RootView`：

- 未登录且没点过「暂不登录」→ `LoginView`（扫码登录；点「暂不登录」会先弹确认）。
- 否则 → `MainPages`：`NavigationStack { TabView(.page) { SearchPage(0), FeedView(1), GamesView(2), MessagesView(3), ProfileView(4) } }`，默认停在第 1 页，
  所以搜索在它左边（「负一页」）。
- 帖子详情、评论、分区、游戏详情、设置等都由根 `NavigationStack` 推入（`HeyPost`、`PostSection` 的 `navigationDestination` 注册在 `MainPages` 上）。
- 全屏看图统一由 `RootView` 的 `.sheet` 弹出，各页面通过 `@Environment(\.openImage)` 调用。
- 帖子详情是两页的 `TabView`：第一页正文（`ScrollView`），第二页 `CommentsList`（顶部放 `ActionBar`：点赞 / 收藏，然后是「写评论」和评论）。
- 分区页 `SectionView`：游戏分区是两页的 `TabView`（负一页 `GameDetailView`，第一页 `SectionPostsView`），普通分区只有帖子列表。
- 个人信息：第四页的卡片点进 `ProfileDetailView`（官方铭牌 + 关注 / 粉丝 / 收藏 / 历史记录入口）。

## 搜索与刷新

- 搜索页：`TextField` 输入完成（`onSubmit` / `onChange`）后推入 `SearchResultsView`；结果页顶部也有输入框，可直接改关键词再搜（`SearchViewModel.search` 用 `generation` 丢弃旧关键词的结果）。
  关键词经 `SearchQuery.normalize`：去掉拼音输入法在音节间留下的特殊空格（U+2006 等）和汉字之间的空格。
- 搜索记录 `SearchHistory`：UserDefaults，保留 2 / 5 / 10 条；`SearchContext.term` 只在内存里，第二页据此显示「相关游戏」（`search_type=game`）。
- 全量刷新：`FeedViewModel.hardRefresh()` 先清空 `posts`，以 `pull=1` 重新获取，拿到新内容后（「自动清除缓存」开启时）清缓存，再预获取新帖子。
  触发方式：系统的 `.refreshable`，以及兜底的 `DragGesture`（`pullToRefreshFallback`：拖动开始时列表顶部哨兵 `TopSentinel` 可见、向下拖超过 60pt）。
  第二页的全量刷新同时刷新用户信息（`ProfileStore`）。

## 本地缓存与预获取

- `DiskImageCache`（`Caches/WeyBox/<分类>/`）保存下载到的图片数据，分类：`postImage` 帖子图片、`avatar` 作者头像、`comment` 评论图片、`userAvatar` 用户自己的头像 / 铭牌；超过 60 MB 时按最久未用清理（用户头像除外）。
  `ImageLoader`：内存 → 磁盘 → 联网。
- `ContentCache`（内存）保存预获取的帖子内容和第一页评论。`Prefetcher` 在 Feed 加载后依次取前 4 篇帖子的内容、前 2 张图、作者头像和第一页评论，
  一次一篇、间隔 0.8 秒，遇到「需要登录」就停止；设置里可关闭。
- 全量刷新后的清除顺序（`CacheManager.clearForRefresh`）：帖子图片 → 作者头像 → 帖子内容 → 评论（含评论图片）；`userAvatar` 不清除。
  设置里的「清除缓存」（`CacheManager.clearAll`）清除全部，包括自己的头像。
- 用户头像换了（`ProfileStore` 发现地址变化）会只更新 `userAvatar` 分类。

## 错误展示与 Debug 模式

所有界面错误都经过 `ErrorText.show(error, "加载帖子")`：Debug 模式开启时显示详细原因（错误码、主机名、服务器返回的内容、字段名等），
关闭时只显示「加载帖子出错，请联系开发者」。「需要登录」这类用户自己能处理的状态不受影响。

## 表情

表情全部写在 `EmojiMap.swift`（静态，不在线更新）。`RichText` 用 `Text + Text(Image)` 把表情内联进文字，并 `baselineOffset(-3)` 往下偏移一点和文字对齐。
想补充新表情：设置 › Debug 模式 › 「导出新表情」会把在线表情库里 `EmojiMap` 还没有的条目打印到 Xcode 控制台，复制进 `EmojiMap.swift`。

## 首次启动联网

`NetworkAccess.primeIfNeeded()` 在首次启动时对官方 API 主机发一个无账号信息的 HEAD 请求，让系统有机会弹出联网授权提示；
`NetworkMonitor`（`NWPathMonitor`）监听网络，没网时第一页显示提示。

## 请求与签名

`WeyboxAPI.send`：

1. 生成 `_time`、`nonce`，用 `WeyboxSigner.hkey(path:time:nonce:)` 计算 `hkey`（只与路径、时间、nonce 有关）。
2. 拼查询参数；写接口（POST）用 `application/x-www-form-urlencoded` 发 body。
3. 已登录时带 `Cookie`；**只发往 `api.xiaoheihe.cn`**，使用 `SameHostRedirectGuard` 拒绝跨域跳转。
4. 会话是 `ephemeral`，不存 cookie、不落盘缓存；响应体上限 5 MB；TLS 版本使用系统默认（不手动指定）。
   `waitsForConnectivity` 让手表在联网未就绪时等待；读请求遇到瞬时错误（TLS 握手失败、连接中断、超时、DNS）自动重试，POST 不重试。
   网络错误由 `NetworkDiagnostics.describe` 翻译成中文并带上错误码 / 主机名。
5. `status == "show_captcha"` 映射为 `APIError.needLogin`；`failed` 映射为带原因的 `APIError.server`。

`WeyboxSigner` 是 `tools/ref_hkey.py` 的逐行移植（该 Python 版由真实抓包向量验证，见 `tests/`）。

## 登录态

`AuthStore`（单例，`ObservableObject`）只发布 `isLoggedIn`；Cookie 本体存在 Keychain
（`kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`、不同步），网络层通过 `AuthStore.cookie` 直接读取。
扫码登录流程：`get_qrcode_url` → 手表用 `QRCode` 画二维码 → 每 2 秒轮询 `qr_state` → 响应里出现 `user_pkey` 即成功。

## 图片

- 所有图片都用 `RemoteImage` + `ImageLoader`（不用 `AsyncImage`）：**手表解不了 WebP**，图床支持 imageMogr2，所以遇到 WebP 或需要缩略图时直接向图床要 PNG / JPG 缩略图
  （`?imageMogr2/auto-orient/ignore-error/1/format/png/thumbnail/…`），动图 WebP 转 GIF；只接受 https，响应上限 5 MB。
- 二维码：watchOS 没有 CoreImage，所以 `QRCode.swift` 自己实现了编码（byte 模式、纠错 L、自动选版本和掩码）。

## 内容解析

帖子详情里 `text` 是 JSON 数组（`html` / `text` / `img` / `video` 节点）；`HTMLText.blocks(from:)` 先把所有 `<img>`（优先 `data-original` / `data-src`）换成占位符，
再用正则拆成「段落 / 图片 / 引用 / 标题 / 列表」，所以不管图片出现在 `<p>`、`<div>`、`<a>` 里还是直接裸露都不会丢；`img` 节点和 `link.imgs` 里的图片按顺序补在后面（去重）。
列表缩略图在 `imgs` 为空时会回退到 `thumb` / `cover` / `video_thumb` 等字段。输入有长度上限，避免超长数据拖慢正则。

## 已知限制

- 依赖网页端私有接口，字段名和参数可能随时变化；未确认的字段会「找不到就不显示」。
- 发评论缺 `_rnd` 签名。
- 分区帖子、游戏详情、消息、关注 / 粉丝 / 收藏 / 历史、热门搜索、官方铭牌的参数或字段名没有文档（带「推测」标记），打开 Debug 模式可以看到详细报错 / 字段名。
- 手表不播放视频，只显示封面。
- 详情里的「已点赞 / 已收藏 / 收藏数」字段名是推测的，见 [API.md](API.md)。
