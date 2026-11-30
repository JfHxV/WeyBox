# 接口说明

> 全部来自浏览器网页端的请求与作者的实测，**没有官方文档**。参数可能随时变化。

## 公共参数

已登录的网页端请求（发评论等写接口使用这套，和浏览器抓包一致）：

```
app=heybox  heybox_id=<用户 id>  os_type=web  x_app=heybox_website  x_client_type=web
x_os_type=Windows  x_client_version=  client_type=web  web_version=3.0  version=999.0.4
+ hkey  _time  nonce            （写接口再加 _rnd，见下）
```

读接口使用 `web_version=2.5`，并带 `device_id`（随机生成）。

## 签名 hkey

只与「路径 + 时间 + nonce」有关，实现见 `Sources/WeyBox/API/WeyboxSigner.swift`，Python 参考实现是 `tools/ref_hkey.py`；`tests/test_hkey.py` 用真实抓包向量验证。

## 读接口

| 接口 | 说明 |
|---|---|
| `GET /bbs/app/feeds` | 动态列表（`offset`、`pull=0`、`dw`） |
| `GET /bbs/app/link/tree` | 帖子详情（`link_id`）与评论（`page`、`limit=20`、`owner_only=0`），评论里第 0 项是层主，其余是回复 |
| `GET /bbs/app/api/general/search/v1` | 帖子搜索：`q`、`search_type=link`、`sort_filter`、`is_pull_down=0`、`offset`、`limit`（可到 30）。`items[]` 是混排的（`type`：link / game / space / topic…），翻页的 `offset` 按**返回的条目总数**累加；标题里带命中高亮标签 |
| `GET /bbs/app/api/emojis/list` | 在线表情库。App 运行时不用它；只有「设置 › Debug 模式 › 导出新表情」会读它，把 `EmojiMap` 里还没有的条目打印到控制台 |
| `GET /bbs/app/api/search/welcome_page/v2` | 热门搜索（**推测**：返回结构没有文档，客户端只从列表项里取 `word` / `keyword` 等字段） |
| `GET /bbs/app/api/general/search/v1`（`search_type=game`） | 搜索相关游戏（第二页） |
| `GET /bbs/app/topic/feeds` | 分区下的帖子（**推测**：`topic_id`、`offset`、`limit`） |
| `GET /bbs/app/topic/categories` | 分区目录（**推测**：客户端递归查找带 `topic_id` 和 `name` 的条目） |
| `GET /game/get_game_detail/` | 游戏详情（**推测**：`steam_appid`；字段名按候选依次找） |
| `GET /bbs/app/profile/following/list`、`/follower/list` | 关注 / 粉丝（**推测**：`userid`、`offset`、`limit`） |
| `GET /bbs/app/profile/fav/folder/v2/links` | 收藏的帖子（**推测**：`enable_new_style_collect=1`、`dw`、`offset`、`limit`） |
| `GET /bbs/app/profile/history/visit` | 浏览历史（**推测**：`offset`、`limit`） |
| `GET /bbs/app/user/message` | 消息（**推测**：`list_type`：0 回复我的 / 1 赞与收藏 / 2 综合） |
| `GET /bbs/app/feeds` 的 `pull` | `pull=1` 是下拉刷新（服务器会换一批全新内容），`pull=0` 是普通加载 |
| `GET /bbs/app/profile/user/profile` | 个人资料（`userid`）；获赞取自 `bbs_info.awd_num`，收藏数取自 `bbs_info.favour_num`，`be_favoured_num` 是「获得收藏」；官方铭牌的字段名未知，客户端按 `nameplate` / `plate` / `dynamic` / `level_info.*` 的图片地址依次找 |
| `GET /bbs/app/comment/sub/comments` | 某层楼的全部回复，参数 `link_id`、`root_comment_id`、`offset`、`limit`（一份第三方资料与此一致，但本项目未实测） |

## 登录

| 接口 | 说明 |
|---|---|
| `GET /account/get_qrcode_url/` | 取二维码内容，`result.qr_url` 里的 `qr` 参数是轮询 key |
| `GET /account/qr_state/` | 轮询；成功时 `Set-Cookie` 里出现非空的 `user_pkey` |

## 写接口（POST，form body）

已用浏览器抓包确认 body：

| 接口 | body |
|---|---|
| `/bbs/app/profile/award/link` | `link_id` + `award_type`：**1 = 点赞，0 = 取消** |
| `/bbs/app/comment/support` | `comment_id` + `support_type`：1 = 点赞，**2 = 取消**（0 会把评论隐藏，不要发） |
| `/bbs/app/link/favour` | `favour_type` + `link_id`：**2 = 取消收藏**；收藏按 1 / 2 的规律推测为 `favour_type=1` |
| `/bbs/app/comment/create` | `is_cy=0`、`link_id`、`root_id`、`reply_id`、`text`（一级评论的 `root_id` / `reply_id` 为 `-1`） |

> **关于收藏 / 点赞的取值**：本项目按浏览器抓包使用 `favour_type=2` = 取消收藏、`award_type` 1 / 0 = 点赞 / 取消。
> 有一份第三方资料对 `/bbs/app/link/favour` 的 `favour_type` 写成「1 点赞、2 收藏」，与抓包不一致——以抓包为准；若行为异常请自行抓包核对。

### `_rnd`（未实现）

发评论的 URL 还要带 `_rnd=15:<64 位十六进制>`。算法不在本项目里，没有它服务器返回「缺失参数」。
`Sources/WeyBox/API/RndSigner.swift` 是预留的挂载点，返回 `nil` 表示不带。

## 详情里的状态字段（推测）

「点赞数 / 已点赞 / 已收藏 / 收藏数」的字段名没有文档，代码按候选名依次找，找不到就是 `nil`（界面不显示）。
找不到收藏数时，帖子页底部会列出 `link` 里名字相关的字段，方便补全。

## 不实现的接口

- **手机验证码登录**：没有接口资料，且发送验证码通常伴随人机验证。
- **签到** `/task/sign_v3/sign`：App 专用接口，签名依赖 App 原生库，与网页端不同；现有脚本靠提取原生库或第三方签名服务，会泄露账号信息，本项目不提供也不接受相关 PR。

## 怎么抓包补全接口

1. 电脑浏览器打开 xiaoheihe.cn 并登录，F12 ▸ Network ▸ Fetch/XHR。
2. 手动点一次对应按钮，点那条请求 ▸ Payload（负载），抄下 **Form Data**；或右键 ▸ Copy ▸ **Copy as fetch**（不含 Cookie）。
3. 取消类操作要分别抓「第一次点」和「第二次点」两条。
4. **提交 issue 前脱敏**：不要贴 Cookie、令牌、`heybox_id`、完整 URL 里的个人参数。
