import Foundation

enum APIError: LocalizedError {
    case server(String)
    case badResponse
    case needLogin
    case notLoggedIn
    case network(String)

    var errorDescription: String? {
        switch self {
        case .server(let m): return m.isEmpty ? "服务器拒绝了请求" : m
        case .badResponse: return "响应格式不正确"
        case .needLogin: return "小黑盒要求验证，请先登录"
        case .notLoggedIn: return "请先登录"
        case .network(let m): return m
        }
    }
}

/// 登录 Cookie 只会发给这个主机
let weyboxAPIHost = "api.xiaoheihe.cn"

/// 只允许同主机的 HTTPS 跳转：服务器（或中间人）不能借 3xx 把 Cookie 带到别的域名
private final class SameHostRedirectGuard: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        if request.url?.scheme == "https", request.url?.host == weyboxAPIHost {
            completionHandler(request)
        } else {
            completionHandler(nil)
        }
    }
}

final class WeyboxAPI {
    static let shared = WeyboxAPI()

    private let host = "https://" + weyboxAPIHost
    private let treePath = "/bbs/app/link/tree"
    private let userAgent = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/122.0.0.0 Safari/537.36"

    // 写接口。点赞 / 评论点赞 / 取消收藏 / 发评论的 body 都来自浏览器抓包；
    // 全部评论、收藏（favour_type=1）是按规律推测的；发评论还缺 _rnd 签名（见 RndSigner.swift）。
    private let subCommentsPath = "/bbs/app/comment/sub/comments"    // 推测
    private let linkAwardPath = "/bbs/app/profile/award/link"        // 帖子点赞 / 取消
    private let commentSupportPath = "/bbs/app/comment/support"      // 评论点赞 / 取消
    private let commentCreatePath = "/bbs/app/comment/create"        // 发评论
    private let linkFavourPath = "/bbs/app/link/favour"              // 收藏 / 取消收藏

    // 取值：帖子点赞 award_type 1 = 点赞、0 = 取消；评论 support_type 1 = 点赞、2 = 取消；收藏 favour_type 1 / 2。
    private let awardLike = "1", awardCancel = "0"
    private let supportLike = "1", supportCancel = "2"
    private let favourOn = "1", favourOff = "2"

    private let session: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.httpShouldSetCookies = false
        cfg.httpCookieStorage = nil
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        cfg.urlCache = nil                                   // API 响应不落盘
        // 不再手动指定 TLS 版本：系统默认就已满足 ATS（TLS 1.2+），改动它会改变握手特征，可能被服务器拒绝
        cfg.waitsForConnectivity = true                      // 手表经 iPhone / Wi-Fi 联网还没就绪时，等一等而不是立刻报错
        cfg.timeoutIntervalForResource = 45
        return URLSession(configuration: cfg, delegate: SameHostRedirectGuard(), delegateQueue: nil)
    }()

    // 发评论限速：防止误触连发把账号刷进风控
    private let throttleLock = NSLock()
    private var lastCommentAt = Date.distantPast

    private func throttleComment(seconds: TimeInterval = 15) throws {
        throttleLock.lock()
        defer { throttleLock.unlock() }
        let wait = seconds - Date().timeIntervalSince(lastCommentAt)
        if wait > 0 { throw APIError.server("操作太频繁，请 \(Int(wait.rounded(.up))) 秒后再试") }
        lastCommentAt = Date()
    }

    private var deviceId: String {
        let key = "weybox.deviceId"
        let defaults = UserDefaults.standard
        if let id = defaults.string(forKey: key), !id.isEmpty { return id }
        // 旧版本的键名：沿用旧 ID，避免升级后设备标识突然变化
        let id = defaults.string(forKey: "heywear.deviceId").flatMap { $0.isEmpty ? nil : $0 }
            ?? UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        defaults.set(id, forKey: key)
        defaults.removeObject(forKey: "heywear.deviceId")
        return id
    }

    /// uid 为 nil 表示整个 heybox_id 参数都不带
    private func webParams(version: String = "2.5", uid: String? = "") -> [(String, String)] {
        var p: [(String, String)] = [("os_type", "web"), ("client_type", "web"), ("version", "999.0.4"),
                                     ("web_version", version), ("x_client_type", "web"), ("x_app", "heybox_website")]
        if let uid { p.append(("heybox_id", uid)) }
        p.append(("x_os_type", "Windows"))
        return p
    }

    // MARK: - 底层请求（签名 + Cookie + 错误处理）

    private func send(path: String, query: [(String, String)], form: [(String, String)]? = nil,
                      useCookie: Bool = true) async throws -> (Data, HTTPURLResponse) {
        let time = WeyboxSigner.time()
        let nonce = WeyboxSigner.nonce(time: time)
        let hkey = WeyboxSigner.hkey(path: path, time: time, nonce: nonce)

        var comps = URLComponents(string: host + path)!
        var all = query + [("_time", time), ("nonce", nonce), ("hkey", hkey)]
        if form != nil, let rnd = RndSigner.rnd(path: path, time: time, nonce: nonce) {
            all.append(("_rnd", rnd))
        }
        comps.queryItems = all.map { URLQueryItem(name: $0.0, value: $0.1) }
        guard let url = comps.url, url.scheme == "https", url.host == weyboxAPIHost else {
            throw APIError.badResponse
        }

        var req = URLRequest(url: url, timeoutInterval: 20)
        req.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        req.setValue("https://www.xiaoheihe.cn/", forHTTPHeaderField: "Referer")
        if let form {
            req.httpMethod = "POST"
            req.setValue("application/x-www-form-urlencoded; charset=UTF-8", forHTTPHeaderField: "Content-Type")
            req.setValue("https://www.xiaoheihe.cn", forHTTPHeaderField: "Origin")
            req.httpBody = Self.formEncode(form).data(using: .utf8)
        }
        let cookie = AuthStore.cookie
        if useCookie, !cookie.isEmpty { req.setValue(cookie, forHTTPHeaderField: "Cookie") }

        // 只有读请求会自动重试；POST（点赞 / 评论等）可能已经到达服务器，重试有重复提交的风险
        let canRetry = (form == nil)
        var attempt = 0
        while true {
            do {
                let (data, resp) = try await session.data(for: req)
                guard let http = resp as? HTTPURLResponse, data.count <= 5_000_000 else {
                    throw APIError.badResponse
                }
                return (data, http)
            } catch let e as URLError where e.code == .cancelled {
                throw e                                       // 界面层靠它判断「只是被取消」
            } catch let e as APIError {
                throw e
            } catch {
                if canRetry, attempt < 2, NetworkDiagnostics.isTransient(error) {
                    attempt += 1
                    try await Task.sleep(nanoseconds: UInt64(attempt) * 800_000_000)
                    continue
                }
                if error is CancellationError { throw error }
                throw APIError.network(NetworkDiagnostics.describe(error))
            }
        }
    }

    private static func formEncode(_ items: [(String, String)]) -> String {
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        func enc(_ s: String) -> String { s.addingPercentEncoding(withAllowedCharacters: allowed) ?? s }
        return items.map { "\(enc($0.0))=\(enc($0.1))" }.joined(separator: "&")
    }

    private func request(path: String, query: [(String, String)], form: [(String, String)]? = nil) async throws -> [String: Any] {
        let (data, http) = try await send(path: path, query: query, form: form)
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            let body = String(data: data, encoding: .utf8) ?? ""
            throw APIError.server("HTTP \(http.statusCode) 非 JSON：\(body.prefix(120))")
        }
        let status = root.str("status")
        if status == "show_captcha" { throw APIError.needLogin }
        if status == "failed" {
            var m = "HTTP \(http.statusCode) \(root.str("msg"))"
            if let r = root["result"], !(r is NSNull) { m += "\n" + String(String(describing: r).prefix(150)) }
            throw APIError.server(m)
        }
        return root
    }

    // MARK: - QR 登录

    private func loginParams() -> [(String, String)] {
        [("os_type", "web"), ("app", "web"), ("client_type", "web"), ("version", "999.0.4"), ("web_version", "2.5"),
         ("x_client_type", "web"), ("x_app", "heybox_website"), ("heybox_id", ""), ("x_os_type", "Windows"),
         ("device_info", "Edge"), ("device_id", deviceId)]
    }

    func fetchQRLogin() async throws -> QRLogin {
        var p = loginParams()
        p += [("_notip", "true")]
        let (data, http) = try await send(path: "/account/get_qrcode_url/", query: p, useCookie: false)
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw APIError.server("HTTP \(http.statusCode) 响应不是 JSON")
        }
        if root.str("status") == "failed" { throw APIError.server(root.str("msg")) }
        guard let qrUrl = root.dict("result")?.str("qr_url"), !qrUrl.isEmpty else {
            throw APIError.server("没有获取到 qr_url（status=\(root.str("status"))）")
        }
        guard let key = URLComponents(string: qrUrl)?.queryItems?.first(where: { $0.name == "qr" })?.value,
              !key.isEmpty else {
            throw APIError.server("无法从 qr_url 取出 key")
        }
        return QRLogin(url: qrUrl, key: key)
    }

    func checkQR(key: String) async throws -> QRState {
        var p = loginParams()
        p += [("qr", key)]
        let (data, http) = try await send(path: "/account/qr_state/", query: p, useCookie: false)

        let cookie = CookieParser.clean(http)
        if CookieParser.hasSession(cookie) { return .success(cookie: cookie) }

        let body = String(data: data, encoding: .utf8) ?? ""
        if body.contains("ready") || body.contains("scanned") || body.contains("\"status\":1") {
            return .scanned
        }
        return .waiting
    }

    // MARK: - 动态列表

    /// pull = true 是「下拉刷新」：服务器会换一批全新的内容
    func fetchFeed(offset: Int, pull: Bool = false) async throws -> [HeyPost] {
        var p: [(String, String)] = [("pull", pull ? "1" : "0"), ("offset", String(offset)), ("dw", "304"), ("app", "web")]
        p += webParams()
        p += [("device_id", deviceId)]

        let root = try await request(path: "/bbs/app/feeds", query: p)
        let links = (root.dict("result")?["links"] as? [[String: Any]]) ?? []
        return links.compactMap { parsePost($0) }
    }

    // MARK: - 搜索（GET /bbs/app/api/general/search/v1）

    /// 返回 (帖子, 服务器本页返回的条目总数)。
    /// 结果是混排的（帖子 / 游戏 / 话题 / 间距占位…），所以翻页的 offset 要按「服务器返回的条目数」累加，而不是帖子数。
    func searchPosts(query: String, offset: Int, limit: Int = 20) async throws -> (posts: [HeyPost], rawCount: Int) {
        var p: [(String, String)] = [("q", query), ("search_type", "link"), ("sort_filter", "default"),
                                     ("is_pull_down", "0"), ("offset", String(offset)), ("limit", String(limit)),
                                     ("app", "heybox")]
        p += webParams()
        p += [("device_id", deviceId)]

        let root = try await request(path: "/bbs/app/api/general/search/v1", query: p)
        guard let result = root.dict("result") else { throw APIError.badResponse }
        let items = (result["items"] as? [[String: Any]]) ?? []
        let posts = items.compactMap { item -> HeyPost? in
            let type = item.str("type")
            guard type.isEmpty || type == "link" else { return nil }      // 跳过 space / game / topic 等
            let body = item.dict("info") ?? item.dict("link") ?? item
            return parsePost(body, stripHighlight: true)
        }
        return (posts, items.count)
    }

    // MARK: - 热门搜索（GET /bbs/app/api/search/welcome_page/v2，返回结构未实测）

    func fetchHotSearches() async throws -> [String] {
        var p: [(String, String)] = [("app", "heybox")]
        p += webParams()
        p += [("device_id", deviceId)]
        let root = try await request(path: "/bbs/app/api/search/welcome_page/v2", query: p)
        var found: [String] = []
        if let r = root["result"] { collectHotWords(r, depth: 0, into: &found) }
        var seen = Set<String>()
        return found.map { HTMLText.plain($0) }
            .filter { !$0.isEmpty && $0.count <= 30 && seen.insert($0).inserted }
            .prefix(10).map { $0 }
    }

    // MARK: - 表情库（GET /bbs/app/api/emojis/list）
    // 注意：App 运行时不会用它更新表情（表情全部写在 EmojiMap.swift 里）；
    // 它只给「设置 › Debug 模式 › 导出新表情」用，方便开发者把新表情的代码抄进 EmojiMap。

    /// 返回「表情代码 → 图片地址」。接口返回结构没有文档，所以递归地找「带 cube_ / heygirl_ 名字且有图片地址」的条目。
    func fetchEmojiList() async throws -> [String: String] {
        var p: [(String, String)] = [("app", "heybox")]
        p += webParams()
        p += [("device_id", deviceId)]

        let root = try await request(path: "/bbs/app/api/emojis/list", query: p)
        var found: [String: String] = [:]
        if let result = root["result"] { collectEmojis(result, depth: 0, into: &found) }
        return found
    }

    // MARK: - 帖子详情

    func fetchDetail(for post: HeyPost) async throws -> PostDetail {
        var p: [(String, String)] = [("link_id", post.linkId), ("app", "heybox")]
        p += webParams()
        p += [("device_info", "Chrome"), ("device_id", deviceId)]

        let root = try await request(path: treePath, query: p)
        guard let link = root.dict("result")?.dict("link") else {
            let keys = root.dict("result")?.keys.sorted().joined(separator: ",") ?? "无"
            throw APIError.server("找不到帖子内容\nstatus=\(root.str("status"))\nmsg=\(root.str("msg"))\nresult 键：\(keys)")
        }

        let user = link.dict("user")
        let df = DateFormatter()
        df.dateFormat = "MM-dd HH:mm"
        let time = df.string(from: Date(timeIntervalSince1970: TimeInterval(link.int("create_at"))))

        // text 字段是一个 JSON 数组字符串：[{type: "html" | "text" | "img" | "video", ...}]；纯文字帖里它本身就是 HTML
        var nodes: [[String: Any]] = []
        let raw = link.str("text")
        if raw.hasPrefix("["), raw.utf8.count < 2_000_000, let data = raw.data(using: .utf8),
           let arr = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] {
            nodes = arr
        }

        var blocks: [ContentBlock] = []
        var seenImages = Set<String>()          // 已出现的图片（去掉查询参数后比较），避免同一张图出现两次

        func addImage(_ u: URL, isVideo: Bool = false) {
            let key = u.absoluteString.split(separator: "?").first.map(String.init) ?? u.absoluteString
            guard seenImages.insert(key).inserted else { return }
            blocks.append(ContentBlock(.image(u, isVideo: isVideo)))
        }
        func append(_ list: [ContentBlock]) {
            for b in list {
                if case .image(let u, let v) = b.kind { addImage(u, isVideo: v) } else { blocks.append(b) }
            }
        }
        func firstURL(_ values: [String]) -> URL? { values.lazy.compactMap { httpsURL($0) }.first }

        if nodes.isEmpty {
            if !raw.isEmpty { append(HTMLText.blocks(from: raw)) }
        } else {
            for n in nodes {
                switch n.str("type") {
                case "html", "text":
                    append(HTMLText.blocks(from: n.str("text")))        // 正文里内嵌的图片也会按顺序保留
                case "img":
                    if let u = httpsURL(n.str("url")) { addImage(u) }   // 图文帖的配图是单独的 img 节点
                case "video":
                    if let c = firstURL([n.str("thumb"), n.str("video_thumb"), n.str("cover"), link.str("video_thumb")]) {
                        addImage(c, isVideo: true)
                    }
                default:
                    break
                }
            }
        }
        // 没有任何文字：退回摘要
        if !blocks.contains(where: { if case .text = $0.kind { return true } else { return false } }) {
            let desc = (link.str("description").nonEmpty ?? post.summary).trimmed
            if !desc.isEmpty { blocks.insert(ContentBlock(.text(desc)), at: 0) }
        }
        // link.imgs 里的图片（有的帖子图片只在这里）
        for u in imageList(link) { addImage(u) }
        if seenImages.isEmpty { for u in post.images { addImage(u) } }
        if link.int("has_video") == 1 {
            if let c = firstURL([link.str("video_thumb"), link.str("video_img")]) { addImage(c, isVideo: true) }
            blocks.append(ContentBlock(.text("▶︎ 这条内容含视频，手表暂不支持播放")))
        }

        // 分区（话题 / 社区）
        let topicDicts = (link["topics"] as? [[String: Any]]) ?? []
        let sections = topicDicts.compactMap { parseSection($0) }
        let sectionDebug = topicDicts.isEmpty
            ? "没有 topics 字段（link 键：" + link.keys.sorted().joined(separator: ",") + "）"
            : "分区字段：" + (topicDicts.first?.keys.sorted().joined(separator: ",") ?? "")

        // 点赞数 / 收藏数 / 状态：字段名没有文档，按候选依次找；找不到就是 nil
        let likeCount = link.count(["link_award_num", "award_num", "awd_num", "awarded_num"])
        var favCount = link.count(["favour_num", "link_favour_num", "favour_count", "favoured_num",
                                   "favorite_num", "collect_num", "fav_num", "be_favoured_num"])
        if favCount == nil {
            // 兜底：名字里带 favo / collect 的数字字段
            for k in link.keys.sorted() {
                let lk = k.lowercased()
                if (lk.contains("favo") || lk.contains("collect")) && !lk.hasPrefix("is_") && link[k] is NSNumber {
                    favCount = link.int(k)
                    break
                }
            }
        }

        var debug = sectionDebug
        if favCount == nil {
            let hints = link.keys.sorted().filter { k in
                let lk = k.lowercased()
                return ["favo", "fav", "collect", "award", "awd"].contains { lk.contains($0) }
            }.map { "\($0)=\(link.str($0))" }
            debug += "\n未找到收藏数字段（相关字段：" + (hints.isEmpty ? "无" : hints.joined(separator: ",")) + "）"
        }

        return PostDetail(
            title: link.str("title").nonEmpty ?? post.title,
            author: user?.str("username").nonEmpty ?? post.author,
            avatar: httpsURL(user?.str("avatar")) ?? post.avatar,
            time: time,
            blocks: blocks,
            sections: sections,
            likes: likeCount,
            isLiked: link.flag(["is_award_link", "is_award", "is_awd", "awarded"]),
            isFavoured: link.flag(["is_favour", "is_favoured", "favoured", "is_fav", "is_collect"]),
            favourCount: favCount,
            commentCount: link.int("comment_num"),
            debug: debug
        )
    }

    // MARK: - 评论（page 从 1 开始，每页 20 层）

    func fetchComments(linkId: String, page: Int) async throws -> [HeyComment] {
        var p: [(String, String)] = [("link_id", linkId), ("page", String(page)), ("app", "heybox")]
        p += webParams()
        p += [("limit", "20"), ("owner_only", "0")]

        let root = try await request(path: treePath, query: p)
        let floors = (root.dict("result")?["comments"] as? [[String: Any]]) ?? []

        return floors.compactMap { floor -> HeyComment? in
            guard let group = floor["comment"] as? [[String: Any]], let first = group.first else { return nil }
            var parent = parseComment(first)
            parent.children = group.dropFirst().map { parseComment($0) }   // 第 0 个是层主，其余是回复
            return parent
        }
    }

    /// 某一层楼的全部回复（参数名为推测）
    func fetchSubComments(linkId: String, rootId: String, offset: Int) async throws -> [HeyComment] {
        var p: [(String, String)] = [("link_id", linkId), ("root_comment_id", rootId),
                                     ("offset", String(offset)), ("limit", "20"), ("app", "heybox")]
        p += webParams()
        p += [("device_info", "Chrome"), ("device_id", deviceId)]

        let root = try await request(path: subCommentsPath, query: p)
        guard let result = root.dict("result") else { throw APIError.badResponse }

        // 返回结构没有文档，这里同时兼容"评论数组"和"数组的数组"
        var items: [[String: Any]] = []
        for key in ["comments", "sub_comments", "comment", "list"] {
            if let arr = result[key] as? [[String: Any]] { items = arr; break }
            if let arr = result[key] as? [[[String: Any]]] { items = arr.flatMap { $0 }; break }
        }
        return items.map { parseComment($0) }
    }

    // MARK: - 个人资料（对应 PersonalCenter.kt）

    func fetchProfile() async throws -> UserProfile {
        let userId = AuthStore.shared.userId
        guard !userId.isEmpty else { throw APIError.notLoggedIn }

        let p: [(String, String)] = [
            ("os_type", "web"), ("app", "heybox"), ("client_type", "web"), ("version", "999.0.4"),
            ("web_version", "2.5"), ("x_client_type", "web"), ("x_app", "heybox_website"),
            ("heybox_id", userId), ("x_os_type", "Windows"), ("device_info", "Edge"),
            ("device_id", deviceId), ("userid", userId)
        ]
        let root = try await request(path: "/bbs/app/profile/user/profile", query: p)
        guard let result = root.dict("result"), let detail = result.dict("account_detail") else {
            throw APIError.badResponse
        }
        let bbs = detail.dict("bbs_info")

        // 获赞（be_favoured_num 是「获得收藏」，不是获赞）
        var likes = 0
        var likesKey: String?
        for k in ["awd_num", "awarded_num", "award_num", "be_awarded_num", "link_award_num", "like_num", "be_liked_num"] {
            if let b = bbs, b[k] != nil { likes = b.int(k); likesKey = k; break }
        }

        // 官方铭牌：字段名没有文档，先把所有图片地址收集起来，再按关键字挑
        var urls: [(String, String)] = []
        collectURLs(detail, path: "", depth: 0, into: &urls)
        urls.sort { $0.0 < $1.0 }
        let nameplate = pickNameplate(from: urls)

        var debug: [String] = []
        if likesKey == nil {
            debug.append("未找到获赞字段（bbs_info：" + (bbs?.keys.sorted().joined(separator: ",") ?? "无") + "）")
        }
        if nameplate == nil {
            debug.append("未找到铭牌（图片字段：" + urls.map { $0.0 }.prefix(12).joined(separator: ",") + "）")
        }

        return UserProfile(
            userId: userId,
            nickname: detail.str("username").nonEmpty ?? "用户",
            avatar: httpsURL(detail.str("avatar")),
            level: detail.dict("level_info")?.int("level") ?? 0,
            follows: bbs?.int("follow_num") ?? 0,
            fans: bbs?.int("fan_num") ?? 0,
            likes: likes,
            favours: bbs?.int("favour_num") ?? 0,
            ipLocation: detail.str("ip_location").nonEmpty ?? result.str("ip_location"),
            nameplate: nameplate,
            debug: debug.joined(separator: "\n")
        )
    }

    /// 递归收集 (字段路径, URL) 对，最多 3 层
    private func collectURLs(_ v: Any, path: String, depth: Int, into out: inout [(String, String)]) {
        if depth > 3 { return }
        if let s = v as? String {
            if s.hasPrefix("http") { out.append((path, s)) }
        } else if let d = v as? [String: Any] {
            for (k, vv) in d {
                collectURLs(vv, path: path.isEmpty ? k : path + "." + k, depth: depth + 1, into: &out)
            }
        } else if let a = v as? [Any] {
            for (i, vv) in a.prefix(5).enumerated() {
                collectURLs(vv, path: path + "[\(i)]", depth: depth + 1, into: &out)
            }
        }
    }

    private func pickNameplate(from urls: [(String, String)]) -> URL? {
        // 优先级：名字带 nameplate / plate → 带 dynamic → level_info 下的图片
        let rules: [(String) -> Bool] = [
            { $0.contains("nameplate") || $0.contains("name_plate") || $0.contains("plate") },
            { $0.contains("dynamic") },
            { $0.hasPrefix("level_info") }
        ]
        for rule in rules {
            for (path, url) in urls where rule(path.lowercased()) {
                if let u = httpsURL(url) { return u }
            }
        }
        return nil
    }

    // MARK: - 关注 / 粉丝 / 收藏 / 历史

    enum UserListKind { case following, followers }

    func fetchUsers(_ kind: UserListKind, offset: Int, limit: Int = 20) async throws -> (users: [HeyUser], rawCount: Int) {
        let uid = AuthStore.shared.userId
        guard !uid.isEmpty else { throw APIError.notLoggedIn }
        let path = kind == .following ? "/bbs/app/profile/following/list" : "/bbs/app/profile/follower/list"
        var p: [(String, String)] = [("userid", uid), ("offset", String(offset)), ("limit", String(limit)), ("app", "heybox")]
        p += webParams(uid: uid)
        let root = try await request(path: path, query: p)
        guard let result = root.dict("result") else { throw APIError.badResponse }
        let items = dictArray(in: result, keys: ["list", "users", "follow_list", "fans_list", "following_list", "follower_list", "items"])
        let users = items.compactMap { item -> HeyUser? in
            let u = item.dict("user") ?? item.dict("info") ?? item
            let name = u.str("username").nonEmpty ?? u.str("nickname")
            guard !name.isEmpty else { return nil }
            let id = u.str("userid").nonEmpty ?? u.str("heybox_id").nonEmpty ?? u.str("id").nonEmpty ?? name
            return HeyUser(id: id, name: name, avatar: httpsURL(u.str("avatar")), level: u.dict("level_info")?.int("level") ?? 0)
        }
        return (users, items.count)
    }

    func fetchFavourites(offset: Int, limit: Int = 20) async throws -> (posts: [HeyPost], rawCount: Int) {
        let uid = AuthStore.shared.userId
        guard !uid.isEmpty else { throw APIError.notLoggedIn }
        var p: [(String, String)] = [("enable_new_style_collect", "1"), ("dw", "304"), ("offset", String(offset)),
                                     ("limit", String(limit)), ("app", "heybox")]
        p += webParams(uid: uid)
        let root = try await request(path: "/bbs/app/profile/fav/folder/v2/links", query: p)
        guard let result = root.dict("result") else { throw APIError.badResponse }
        let items = dictArray(in: result, keys: ["links", "list", "items", "favour_links"])
        return (items.compactMap { parsePost($0.dict("link") ?? $0) }, items.count)
    }

    func fetchHistory(offset: Int, limit: Int = 20) async throws -> (posts: [HeyPost], rawCount: Int) {
        let uid = AuthStore.shared.userId
        guard !uid.isEmpty else { throw APIError.notLoggedIn }
        var p: [(String, String)] = [("offset", String(offset)), ("limit", String(limit)), ("app", "heybox")]
        p += webParams(uid: uid)
        let root = try await request(path: "/bbs/app/profile/history/visit", query: p)
        guard let result = root.dict("result") else { throw APIError.badResponse }
        let items = dictArray(in: result, keys: ["links", "list", "items", "history"])
        return (items.compactMap { parsePost($0.dict("link") ?? $0) }, items.count)
    }

    // MARK: - 消息（list_type：0 回复我的 / 1 赞与收藏 / 2 综合）

    func fetchMessages(listType: Int, offset: Int, limit: Int = 20) async throws -> (items: [HeyMessage], rawCount: Int) {
        let uid = AuthStore.shared.userId
        guard !uid.isEmpty else { throw APIError.notLoggedIn }
        var p: [(String, String)] = [("list_type", String(listType)), ("offset", String(offset)),
                                     ("limit", String(limit)), ("app", "heybox")]
        p += webParams(uid: uid)
        let root = try await request(path: "/bbs/app/user/message", query: p)
        guard let result = root.dict("result") else { throw APIError.badResponse }
        let items = dictArray(in: result, keys: ["messages", "list", "items", "msgs", "message_list"])
        let messages = items.enumerated().compactMap { parseMessage($0.element, index: offset + $0.offset) }
        return (messages, items.count)
    }

    // MARK: - 分区（话题 / 社区）与游戏

    /// 分区下的帖子（GET /bbs/app/topic/feeds，参数名按动态列表类推，未实测）
    func fetchTopicFeed(topicId: String, offset: Int, limit: Int = 20) async throws -> (posts: [HeyPost], rawCount: Int) {
        var p: [(String, String)] = [("topic_id", topicId), ("offset", String(offset)), ("limit", String(limit)),
                                     ("pull", "0"), ("dw", "304"), ("app", "web")]
        p += webParams()
        p += [("device_id", deviceId)]
        let root = try await request(path: "/bbs/app/topic/feeds", query: p)
        guard let result = root.dict("result") else { throw APIError.badResponse }
        let items = dictArray(in: result, keys: ["links", "list", "items"])
        return (items.compactMap { parsePost($0.dict("link") ?? $0) }, items.count)
    }

    /// 分区目录（第二页默认内容）：返回结构没有文档，递归查找带 topic_id 和 name 的条目
    func fetchTopics() async throws -> (sections: [PostSection], debug: String) {
        var p: [(String, String)] = [("app", "heybox")]
        p += webParams()
        p += [("device_id", deviceId)]
        let root = try await request(path: "/bbs/app/topic/categories", query: p)
        var found: [PostSection] = []
        var seen = Set<String>()
        if let r = root["result"] { collectTopics(r, depth: 0, into: &found, seen: &seen) }
        let keys = root.dict("result")?.keys.sorted().joined(separator: ",") ?? "无"
        return (found, "result 键：\(keys)")
    }

    /// 搜索相关游戏（和搜索帖子是同一个接口，search_type=game）
    func searchGames(query: String, offset: Int, limit: Int = 20) async throws -> (games: [PostSection], rawCount: Int) {
        var p: [(String, String)] = [("q", query), ("search_type", "game"), ("sort_filter", "default"),
                                     ("is_pull_down", "0"), ("offset", String(offset)), ("limit", String(limit)),
                                     ("app", "heybox")]
        p += webParams()
        p += [("device_id", deviceId)]
        let root = try await request(path: "/bbs/app/api/general/search/v1", query: p)
        guard let result = root.dict("result") else { throw APIError.badResponse }
        let items = (result["items"] as? [[String: Any]]) ?? []
        let games = items.compactMap { item -> PostSection? in
            let type = item.str("type")
            guard type.isEmpty || type == "game" else { return nil }
            return parseGameItem(item.dict("info") ?? item.dict("game") ?? item)
        }
        return (games, items.count)
    }

    /// 游戏详情（GET /game/get_game_detail/，参数名未实测）
    func fetchGameDetail(gameId: String) async throws -> GameInfo {
        var p: [(String, String)] = [("steam_appid", gameId), ("appid", gameId), ("app", "heybox")]
        p += webParams()
        p += [("device_id", deviceId)]
        let root = try await request(path: "/game/get_game_detail/", query: p)
        guard let result = root.dict("result") else { throw APIError.badResponse }
        return parseGame(result)
    }

    // MARK: - 互动（点赞 / 收藏 / 评论）

    func setLinkLike(linkId: String, like: Bool) async throws {
        try await write(path: linkAwardPath,
                        form: [("link_id", linkId), ("award_type", like ? awardLike : awardCancel)])
    }

    func setLinkFavour(linkId: String, on: Bool) async throws {
        try await write(path: linkFavourPath,
                        form: [("favour_type", on ? favourOn : favourOff), ("link_id", linkId)])
    }

    /// 注意：support_type=0 会把评论隐藏，取消点赞是 2。
    func setCommentLike(commentId: String, like: Bool) async throws {
        try await write(path: commentSupportPath,
                        form: [("comment_id", commentId), ("support_type", like ? supportLike : supportCancel)])
    }

    /// rootId / replyId 为空表示发一级评论
    /// 查询参数照抓包里的网页端格式；缺 `_rnd`（见 RndSigner.swift）时服务器会返回「缺失参数」。
    func createComment(linkId: String, text: String, rootId: String, replyId: String) async throws {
        guard text.count <= 1000 else { throw APIError.server("评论太长（最多 1000 字）") }
        try throttleComment()
        let form: [(String, String)] = [
            ("is_cy", "0"), ("link_id", linkId), ("text", text),
            ("root_id", rootId.isEmpty ? "-1" : rootId),
            ("reply_id", replyId.isEmpty ? "-1" : replyId)
        ]
        do {
            try await write(path: commentCreatePath, webVersion: "3.0", capturedShape: true, form: form)
        } catch let e as APIError {
            if case .server(let m) = e, m.contains("缺失"), RndSigner.rnd(path: "", time: "", nonce: "") == nil {
                throw APIError.server(m + "\n（网页端发评论还需要 _rnd 签名，见 RndSigner.swift）")
            }
            throw e
        }
    }

    private func write(path: String, webVersion: String = "3.0", capturedShape: Bool = true,
                       form: [(String, String)]) async throws {
        guard !AuthStore.cookie.isEmpty else { throw APIError.notLoggedIn }
        var q: [(String, String)]
        if capturedShape {
            // 和浏览器抓包里已登录请求的参数一致：带用户 id，不带 device_id / device_info
            q = [("app", "heybox"), ("heybox_id", AuthStore.shared.userId), ("os_type", "web"),
                 ("x_app", "heybox_website"), ("x_client_type", "web"), ("x_os_type", "Windows"),
                 ("x_client_version", ""), ("client_type", "web"), ("web_version", webVersion),
                 ("version", "999.0.4")]
        } else {
            q = [("app", "heybox")]
            q += webParams(version: webVersion)
            q += [("device_info", "Chrome"), ("device_id", deviceId)]
        }

        let root = try await request(path: path, query: q, form: form)
        let status = root.str("status")
        if status != "ok" { throw APIError.server("\(status) \(root.str("msg"))") }
    }
}

// MARK: - 解析辅助

/// 一条帖子（动态列表、搜索结果、分区、收藏、历史共用）。stripHighlight：搜索结果的标题 / 摘要里带命中高亮标签，需要去掉。
private func parsePost(_ item: [String: Any], stripHighlight: Bool = false) -> HeyPost? {
    let linkId = item.str("linkid").nonEmpty ?? item.str("link_id")
    guard !linkId.isEmpty else { return nil }
    var desc = item.str("description")
    var title = item.str("title")
    if stripHighlight {
        desc = HTMLText.plain(desc)
        title = HTMLText.plain(title)
    }
    if title.isEmpty { title = String(desc.prefix(20)) }
    let user = item.dict("user")
    return HeyPost(
        linkId: linkId,
        title: title,
        author: user?.str("username").nonEmpty ?? "匿名",
        avatar: httpsURL(user?.str("avatar")),
        summary: desc,
        images: imageList(item),
        isArticle: item.int("use_concept_type", 1) == 0,
        sections: ((item["topics"] as? [[String: Any]]) ?? []).compactMap { parseSection($0) }
    )
}

/// 帖子的图片列表：imgs（字符串或 {url}）→ 各种封面 / 缩略图字段。有的帖子 imgs 是空的，缩略图在别的字段里。
private func imageList(_ item: [String: Any]) -> [URL] {
    var urls = ((item["imgs"] as? [String]) ?? []).compactMap { httpsURL($0) }
    if urls.isEmpty {
        urls = ((item["imgs"] as? [[String: Any]]) ?? []).compactMap { httpsURL($0.str("url")) }
    }
    if urls.isEmpty {
        for k in ["thumb", "thumbnail", "cover", "pic", "img", "first_img", "video_thumb", "video_img"] {
            if let u = httpsURL(item.str(k)) { urls = [u]; break }
        }
    }
    return urls
}

/// 分区（话题）：必须有 topic_id 和 name。游戏分区会带 steam_appid / game_id 之类的字段。
private func parseSection(_ d: [String: Any]) -> PostSection? {
    let topicId = d.str("topic_id")
    let name = HTMLText.plain(d.str("name"))
    guard !topicId.isEmpty, topicId != "0", !name.isEmpty else { return nil }
    var gameId: String?
    let sources = [d, d.dict("game") ?? [:], d.dict("game_info") ?? [:]]
    outer: for src in sources {
        for k in ["steam_appid", "game_id", "appid", "game_appid", "gameid"] {
            let v = src.str(k)
            if !v.isEmpty, v != "0", v != "-1" { gameId = v; break outer }
        }
    }
    let icon = ["pic_url", "icon", "img", "image", "cover"].lazy.compactMap { httpsURL(d.str($0)) }.first
    return PostSection(id: topicId, topicId: topicId, name: name, icon: icon, gameId: gameId)
}

private func collectTopics(_ any: Any, depth: Int, into out: inout [PostSection], seen: inout Set<String>) {
    if depth > 6 { return }
    if let d = any as? [String: Any] {
        if let s = parseSection(d), seen.insert(s.id).inserted { out.append(s) }
        for v in d.values { collectTopics(v, depth: depth + 1, into: &out, seen: &seen) }
    } else if let a = any as? [Any] {
        for v in a { collectTopics(v, depth: depth + 1, into: &out, seen: &seen) }
    }
}

/// 搜索结果里的一个游戏
private func parseGameItem(_ g: [String: Any]) -> PostSection? {
    let name = HTMLText.plain(g.str("name").nonEmpty ?? g.str("game_name").nonEmpty ?? g.str("title"))
    guard !name.isEmpty else { return nil }
    var gameId = ""
    for k in ["steam_appid", "appid", "game_id", "gameid", "id"] {
        let v = g.str(k)
        if !v.isEmpty, v != "0", v != "-1" { gameId = v; break }
    }
    let topicId = g.str("topic_id").nonEmpty
    let icon = ["image", "game_img", "cover", "header_image", "icon", "pic", "thumb"].lazy.compactMap { httpsURL(g.str($0)) }.first
    return PostSection(id: topicId ?? "game-\(gameId.isEmpty ? name : gameId)", topicId: topicId, name: name,
                       icon: icon, gameId: gameId.isEmpty ? nil : gameId)
}

/// 游戏详情：字段名没有文档，按候选名依次找
private func parseGame(_ result: [String: Any]) -> GameInfo {
    let g = result.dict("game") ?? result.dict("game_detail") ?? result.dict("info") ?? result
    func pick(_ keys: [String]) -> String { keys.lazy.map { g.str($0) }.first { !$0.isEmpty } ?? "" }

    let name = HTMLText.plain(pick(["name", "game_name", "title", "name_en"]))
    let image = ["image", "header_image", "cover", "game_img", "head_image", "thumb", "game_thumb", "pic"]
        .lazy.compactMap { httpsURL(g.str($0)) }.first
    let summary = String(HTMLText.plain(pick(["about_the_game", "short_description", "game_introduction",
                                              "description", "desc", "intro", "summary"])).prefix(300))

    var score = pick(["score", "game_score", "rating", "user_score"])
    if score.isEmpty, let s = g.dict("score_info") ?? g.dict("heybox_info") { score = s.str("score") }

    var tags: [String] = []
    for key in ["tags", "genres", "categories", "game_tags", "tag"] {
        guard let arr = g[key] as? [Any] else { continue }
        for t in arr {
            if let s = t as? String { tags.append(s) }
            else if let d = t as? [String: Any] {
                let n = d.str("name").nonEmpty ?? d.str("desc").nonEmpty ?? d.str("tag_name").nonEmpty ?? d.str("text")
                if !n.isEmpty { tags.append(n) }
            }
        }
        if !tags.isEmpty { break }
    }

    var facts: [GameFact] = []
    func addFact(_ label: String, _ keys: [String]) {
        for k in keys {
            if let arr = g[k] as? [String], !arr.isEmpty { facts.append(GameFact(label: label, value: arr.prefix(3).joined(separator: "、"))); return }
            let v = g.str(k)
            if !v.isEmpty { facts.append(GameFact(label: label, value: v)); return }
        }
    }
    addFact("发行", ["release_date", "publish_date", "release_time"])
    addFact("开发商", ["developers", "developer"])
    addFact("发行商", ["publishers", "publisher"])
    if let price = g.dict("price") {
        let v = price.str("final").nonEmpty ?? price.str("current").nonEmpty ?? price.str("initial").nonEmpty ?? price.str("price")
        if !v.isEmpty { facts.append(GameFact(label: "价格", value: v)) }
    } else {
        addFact("价格", ["price"])
    }

    return GameInfo(name: name, image: image, score: score, tags: Array(tags.prefix(6)), facts: facts, summary: summary,
                    debug: "字段：" + g.keys.sorted().joined(separator: ","))
}

private func parseMessage(_ m: [String: Any], index: Int) -> HeyMessage? {
    let user = m.dict("user") ?? m.dict("from_user") ?? m.dict("sender") ?? [:]
    let link = m.dict("link") ?? m.dict("link_info") ?? [:]
    let text = HTMLText.plain(["text", "content", "msg", "desc", "message", "title"].lazy.map { m.str($0) }.first { !$0.isEmpty } ?? "")
    let linkId = m.str("linkid").nonEmpty ?? m.str("link_id").nonEmpty ?? link.str("linkid").nonEmpty ?? link.str("link_id").nonEmpty
    let name = user.str("username").nonEmpty ?? user.str("nickname")
    guard !text.isEmpty || !name.isEmpty else { return nil }

    let stamp = m.int("create_at", m.int("time", m.int("timestamp")))
    let df = DateFormatter()
    df.dateFormat = "MM-dd HH:mm"
    let time = stamp > 0 ? df.string(from: Date(timeIntervalSince1970: TimeInterval(stamp))) : ""

    let id = m.str("msgid").nonEmpty ?? m.str("id").nonEmpty ?? m.str("commentid").nonEmpty ?? "\(index)-\(text.prefix(8))"
    return HeyMessage(id: id, userName: name.nonEmpty ?? "小黑盒", avatar: httpsURL(user.str("avatar")),
                      text: text, time: time, linkId: linkId, postTitle: link.str("title").nonEmpty ?? m.str("link_title"))
}

/// 在 result 里找「由字典组成的数组」：先按候选键名，找不到再取任意一个非空的
private func dictArray(in result: [String: Any], keys: [String]) -> [[String: Any]] {
    for k in keys {
        if let a = result[k] as? [[String: Any]] { return a }
    }
    for (_, v) in result {
        if let a = v as? [[String: Any]], !a.isEmpty { return a }
    }
    return []
}

/// 热门搜索词：只从「列表项」里取（字符串，或字典里的 word / keyword 等字段），避免把栏目标题当成搜索词
private func collectHotWords(_ any: Any, depth: Int, into out: inout [String]) {
    if depth > 6 { return }
    if let d = any as? [String: Any] {
        for v in d.values { collectHotWords(v, depth: depth + 1, into: &out) }
    } else if let a = any as? [Any] {
        for item in a {
            if let s = item as? String {
                out.append(s)
            } else if let d = item as? [String: Any] {
                if let w = ["word", "keyword", "hot_word", "query", "q", "search_word"].lazy.map({ d.str($0) }).first(where: { !$0.isEmpty }) {
                    out.append(w)
                } else if !d.values.contains(where: { $0 is [Any] }),
                          let w = ["text", "title", "name"].lazy.map({ d.str($0) }).first(where: { !$0.isEmpty }) {
                    out.append(w)
                }
                collectHotWords(d, depth: depth + 1, into: &out)
            }
        }
    }
}

private func collectEmojis(_ any: Any, depth: Int, into out: inout [String: String]) {
    if depth > 6 { return }
    if let d = any as? [String: Any] {
        var code: String?
        var url: String?
        for k in ["name", "code", "text", "emoji", "emoji_name", "title", "alias", "key", "desc"] {
            if let s = d[k] as? String, let c = emojiCode(s) { code = c; break }
        }
        for k in ["url", "img", "image", "img_url", "image_url", "src", "icon", "pic", "static_url", "png", "thumb"] {
            if let s = d[k] as? String, s.hasPrefix("http") { url = s; break }
        }
        if let code, let url { out[code] = url }
        for v in d.values { collectEmojis(v, depth: depth + 1, into: &out) }
    } else if let a = any as? [Any] {
        for v in a { collectEmojis(v, depth: depth + 1, into: &out) }
    }
}

/// "[cube_滑稽]" / "cube_滑稽" → "cube_滑稽"；只接受 cube_ 与 heygirl_ 系列
private func emojiCode(_ s: String) -> String? {
    let t = s.trimmingCharacters(in: CharacterSet(charactersIn: "[] \n"))
    guard t.hasPrefix("cube_") || t.hasPrefix("heygirl_"), t.count <= 40, !t.contains(" ") else { return nil }
    return t
}

private func parseComment(_ c: [String: Any]) -> HeyComment {
    let user = c.dict("user")
    let df = DateFormatter()
    df.dateFormat = "MM-dd"
    let date = df.string(from: Date(timeIntervalSince1970: TimeInterval(c.int("create_at"))))
    let firstImg = (c["imgs"] as? [[String: Any]])?.first?.str("url")

    return HeyComment(
        id: c.str("commentid"),
        userName: user?.str("username").nonEmpty ?? "匿名",
        avatar: httpsURL(user?.str("avatar")),
        content: HTMLText.plain(c.str("text")),
        time: date,
        location: c.str("ip_location"),
        likes: c.int("up"),
        isLiked: c.int("is_support") == 1,     // 字段名是推测的
        isOwner: c.int("is_link_owner") == 1,
        childCount: c.int("child_num"),
        imageURL: httpsURL(firstImg)
    )
}

private extension Dictionary where Key == String, Value == Any {
    func str(_ k: String) -> String {
        if let s = self[k] as? String { return s }
        if let n = self[k] as? NSNumber { return n.stringValue }
        return ""
    }
    func int(_ k: String, _ def: Int = 0) -> Int {
        if let v = self[k] as? Int { return v }
        if let s = self[k] as? String, let v = Int(s) { return v }
        if let d = self[k] as? Double { return Int(d) }
        return def
    }
    func dict(_ k: String) -> [String: Any]? { self[k] as? [String: Any] }

    /// 候选字段里第一个"存在且不是 null"的
    func firstKey(_ keys: [String]) -> String? {
        keys.first { self[$0] != nil && !(self[$0] is NSNull) }
    }
    func count(_ keys: [String]) -> Int? {
        guard let k = firstKey(keys) else { return nil }
        return int(k)
    }
    func flag(_ keys: [String]) -> Bool? {
        guard let k = firstKey(keys) else { return nil }
        if let b = self[k] as? Bool { return b }
        return int(k) == 1
    }
}

private extension String {
    var nonEmpty: String? { isEmpty ? nil : self }
}
