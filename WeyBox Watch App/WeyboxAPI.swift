import Foundation
import CryptoKit
import UIKit
import Security

enum APIError: LocalizedError {
    case server(String)
    case badResponse
    case needLogin
    case securityVerification(appID: String?)
    case notLoggedIn
    case network(String)
    case contentUnavailable(String)      // 服务器明确说明内容不可显示（违规、删除等）

    var errorDescription: String? {
        switch self {
        case .server(let m): return m.isEmpty ? "服务器拒绝了请求" : m
        case .badResponse: return "响应格式不正确"
        case .needLogin: return "小黑盒要求验证，请先登录"
        case .securityVerification:
            return "小黑盒要求安全验证；本次操作未获服务器接受。请按官方流程完成验证后重试。"
        case .notLoggedIn: return "请先登录"
        case .network(let m): return m
        case .contentUnavailable(let m): return m
        }
    }
}

extension APIError {
    /// 服务器因违规 / 删除等原因不展示内容时，返回它给出的原文；其他情况返回 nil。
    static func unavailableReason(_ msg: String) -> String? {
        let text = msg.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        let keys = ["违规", "违反", "不予显示", "不予展示", "不显示", "已删除", "已被删除", "不可见", "审核", "屏蔽", "下架"]
        return keys.contains(where: text.contains) ? text : nil
    }
}

/// 登录 Cookie 只会发给这个主机
let weyboxAPIHost = "api.xiaoheihe.cn"

private final class COSRedirectGuard: NSObject, URLSessionTaskDelegate {
    private let host: String
    init(host: String) { self.host = host }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        if request.url?.scheme == "https", request.url?.host == host { completionHandler(request) }
        else { completionHandler(nil) }
    }
}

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
    private let apiVersion = "999.0.4"
    // Keep the public web request envelope used by v0.3.0. The later switch to
    // mobile metadata coincided with the reported CAPTCHA regression.
    private let userAgent = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/122.0.0.0 Safari/537.36"

    // 写接口。点赞 / 评论点赞 / 取消收藏 / 发评论的 body 都来自浏览器抓包；
    // 全部评论、收藏（favour_type=1）是按规律推测的；发评论还缺 _rnd 签名（见 RndSigner.swift）。
    private let subCommentsPath = "/bbs/app/comment/sub/comments"    // 推测
    private let linkAwardPath = "/bbs/app/profile/award/link"        // 帖子点赞 / 取消
    private let commentSupportPath = "/bbs/app/comment/support"      // 评论点赞 / 取消
    private let commentCreatePath = "/bbs/app/comment/create"        // 发评论
    private let linkFavourPath = "/bbs/app/link/favour"              // 收藏 / 取消收藏
    // 官网举报弹窗的 GET 原因列表 / POST 帖子举报接口。
    private let reportReasonsPath = "/bbs/app/api/get/forbid_reason"
    private let linkReportPath = "/bbs/app/link/report"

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
    private func mobileParams(uid: String? = nil) -> [(String, String)] {
        var p: [(String, String)] = [("os_type", "web"), ("client_type", "mobile"), ("version", apiVersion),
                                     ("web_version", "2.5"), ("x_client_type", "mobile"),
                                     ("x_app", "heybox"), ("x_os_type", "iOS")]
        if let uid, !uid.isEmpty { p.append(("heybox_id", uid)) }
        return p
    }

    /// 0.3.0 社区接口使用的官网 Web 参数。默认保留空 heybox_id，与旧版请求一致。
    private func webParams(version: String = "2.5", uid: String? = "") -> [(String, String)] {
        var p: [(String, String)] = [("os_type", "web"), ("client_type", "web"), ("version", apiVersion),
                                     ("web_version", version), ("x_client_type", "web"),
                                     ("x_app", "heybox_website")]
        if let uid { p.append(("heybox_id", uid)) }
        p.append(("x_os_type", "Windows"))
        return p
    }

    /// 二维码、折扣游戏和站内消息走的是官网 Web API 参数契约；这些端点拒绝移动端参数。
    private func websiteParams(uid: String? = nil) -> [(String, String)] {
        var p: [(String, String)] = [("os_type", "web"), ("client_type", "web"), ("version", apiVersion),
                                     ("web_version", "2.5"), ("x_client_type", "web"),
                                     ("x_app", "heybox_website"), ("x_os_type", "Windows"),
                                     ("app", "web"), ("device_info", "Edge"), ("device_id", deviceId)]
        if let uid, !uid.isEmpty { p.append(("heybox_id", uid)) }
        return p
    }

    /// 补足移动端通用设备字段；沿用本 App 的稳定随机 ID，不伪造 IMEI 或设备指纹。
    private func completeMobileParams(_ query: [(String, String)]) -> [(String, String)] {
        var p = query
        let isMobile = query.contains {
            ($0.0 == "client_type" || $0.0 == "x_client_type") && $0.1 == "mobile"
        }
        guard isMobile else { return p }
        let keys = Set(query.map(\.0))
        if !keys.contains("app") { p.append(("app", "heybox")) }
        if !keys.contains("device_info") { p.append(("device_info", "iPhone")) }
        if !keys.contains("device_id") { p.append(("device_id", deviceId)) }
        return p
    }

    // MARK: - 底层请求（签名 + Cookie + 错误处理）

    private func send(path: String, query: [(String, String)], form: [(String, String)]? = nil,
                      useCookie: Bool = true, cookieOverride: String? = nil) async throws -> (Data, HTTPURLResponse) {
        // QR login also waits here so an early login cannot race with Keychain
        // restoration and then be overwritten by the older stored value.
        await AuthStore.shared.waitUntilReady()
        let time = WeyboxSigner.time()
        let nonce = WeyboxSigner.nonce(time: time)
        let hkey = WeyboxSigner.hkey(path: path, time: time, nonce: nonce)

        var comps = URLComponents(string: host + path)!
        var all = completeMobileParams(query) + [("_time", time), ("nonce", nonce), ("hkey", hkey)]
        if form != nil, let rnd = RndSigner.rnd(path: path, time: time, nonce: nonce) {
            all.append(("_rnd", rnd))
        }
        comps.queryItems = all.map { URLQueryItem(name: $0.0, value: $0.1) }
        guard let url = comps.url, url.scheme == "https", url.host == weyboxAPIHost else {
            throw APIError.badResponse
        }

        var req = URLRequest(url: url, timeoutInterval: 20)
        req.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        let origin = "https://www.xiaoheihe.cn"
        req.setValue(origin + "/", forHTTPHeaderField: "Referer")
        if let form {
            req.httpMethod = "POST"
            req.setValue("application/x-www-form-urlencoded; charset=UTF-8", forHTTPHeaderField: "Content-Type")
            req.setValue(origin, forHTTPHeaderField: "Origin")
            req.httpBody = Self.formEncode(form).data(using: .utf8)
        }
        let cookie = AuthStore.cookie
        if let cookieOverride {
            if !cookieOverride.isEmpty { req.setValue(cookieOverride, forHTTPHeaderField: "Cookie") }
        } else if useCookie, !cookie.isEmpty {
            req.setValue(cookie, forHTTPHeaderField: "Cookie")
        }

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

    private func request(path: String, query: [(String, String)], form: [(String, String)]? = nil,
                         useCookie: Bool = true) async throws -> [String: Any] {
        // FeedView starts immediately so the watch can render its first screen without
        // waiting for Keychain. Resolve auth before sending so the saved Cookie is
        // attached to the first request; keep endpoint query fields unchanged.
        await AuthStore.shared.waitUntilReady()
        let (data, http) = try await send(path: path, query: query, form: form, useCookie: useCookie)
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            let body = String(data: data, encoding: .utf8) ?? ""
            throw APIError.server("HTTP \(http.statusCode) 非 JSON：\(body.prefix(120))")
        }
        let status = root.str("status")
        if status == "show_captcha" {
            throw APIError.securityVerification(appID: root.str("appid").nonEmpty)
        }
        if status == "failed", let reason = APIError.unavailableReason(root.str("msg")) {
            throw APIError.contentUnavailable(reason)
        }
        if status == "failed" {
            var m = "HTTP \(http.statusCode) \(root.str("msg"))"
            if let r = root["result"], !(r is NSNull) { m += "\n" + String(String(describing: r).prefix(150)) }
            throw APIError.server(m)
        }
        return root
    }

    private func publicCommunityParams() -> [(String, String)] {
        webParams()
    }

    private func publicWebsiteParams() -> [(String, String)] {
        websiteParams(uid: nil)
    }

    // MARK: - QR 登录

    private func loginParams() -> [(String, String)] {
        websiteParams(uid: "")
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
        p += publicCommunityParams()
        p += [("device_id", deviceId)]

        let root = try await request(path: "/bbs/app/feeds", query: p)
        let links = (root.dict("result")?["links"] as? [[String: Any]]) ?? []
        return links.compactMap { parsePost($0) }
    }

    // MARK: - 搜索（GET /bbs/app/api/general/search/v1）

    /// 返回 (帖子, 服务器本页返回的条目总数)。
    /// 结果是混排的（帖子 / 游戏 / 话题 / 间距占位…），所以翻页的 offset 要按「服务器返回的条目数」累加，而不是帖子数。
    func searchPosts(query: String, offset: Int, limit: Int = 20) async throws -> (posts: [HeyPost], rawCount: Int) {
        var p: [(String, String)] = [("q", query), ("search_type", "link"),
                                     ("is_pull_down", "0"), ("offset", String(offset)), ("limit", String(limit)),
                                     ("app", "heybox")]
        p += publicCommunityParams()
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
        p += publicCommunityParams()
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
    // 运行时同步最新表情；EmojiMap.swift 保留常用内置映射作为离线兜底。

    /// 返回「表情代码 → 图片地址」。在线接口按分组返回短代码，需要补上组名前缀。
    func fetchEmojiList() async throws -> [String: String] {
        var p: [(String, String)] = [("app", "heybox")]
        p += publicCommunityParams()
        p += [("device_id", deviceId)]
        let root = try await request(path: "/bbs/app/api/emojis/list", query: p)
        var found: [String: String] = [:]
        if let result = root["result"] { collectEmojis(result, depth: 0, into: &found) }
        return found
    }

    // MARK: - 帖子详情

    func fetchDetail(for post: HeyPost) async throws -> PostDetail {
        var p: [(String, String)] = [("link_id", post.linkId), ("app", "heybox")]
        p += publicCommunityParams()
        p += [("device_info", "Chrome"), ("device_id", deviceId)]

        let root = try await request(path: treePath, query: p)
        guard let link = root.dict("result")?.dict("link") else {
            let keys = root.dict("result")?.keys.sorted().joined(separator: ",") ?? "无"
            if let reason = APIError.unavailableReason(root.str("msg")) { throw APIError.contentUnavailable(reason) }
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

        func addImage(_ u: URL, isVideo: Bool = false, videoURL: URL? = nil) {
            // 用文件名（去掉查询参数、尺寸后缀）去重，避免同一张图以不同尺寸地址再次出现
            let path = u.absoluteString.split(separator: "?").first.map(String.init) ?? u.absoluteString
            let key = path.split(separator: "/").last.map { String($0).components(separatedBy: ".").first ?? String($0) } ?? path
            guard seenImages.insert(key).inserted else { return }
            blocks.append(ContentBlock(.image(u, isVideo: isVideo), videoURL: videoURL))
        }
        func videoLink(_ dict: [String: Any]) -> URL? {
            for k in ["video_url", "url", "src", "mp4_url", "play_url", "video"] {
                if let s = dict[k] as? String, s.contains("."), let u = httpsURL(s),
                   !["jpg", "jpeg", "png", "webp", "gif"].contains(u.pathExtension.lowercased()) { return u }
            }
            return nil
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
                        addImage(c, isVideo: true, videoURL: videoLink(n))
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
        // 正文里已有图片时，不要再把 link.imgs 作为尾部附件重复插入；
        // 有些文章的正文不含图片节点，此时才用列表缩略图补足。
        if seenImages.isEmpty {
            for u in imageList(link) { addImage(u) }
            if seenImages.isEmpty { for u in post.images { addImage(u) } }
        }
        if link.int("has_video") == 1 {
            if let c = firstURL([link.str("video_thumb"), link.str("video_img")]) {
                addImage(c, isVideo: true, videoURL: videoLink(link))
            }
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
        p += publicCommunityParams()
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
        p += publicCommunityParams()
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

    func fetchProfile(userId requestedUserId: String? = nil) async throws -> UserProfile {
        await AuthStore.shared.waitUntilReady()
        let viewerId = AuthStore.shared.userId
        let userId = requestedUserId ?? AuthStore.shared.userId
        guard !userId.isEmpty else { throw APIError.notLoggedIn }

        var p: [(String, String)] = [("app", "heybox")]
        p += webParams(uid: viewerId)
        p += [("device_info", "Edge"), ("device_id", deviceId), ("userid", userId)]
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
            debug: debug.joined(separator: "\n"),
            isFollowed: detail.flag(["is_follow", "is_followed", "is_following"])
        )
    }

    func fetchUserPosts(userId: String, offset: Int, limit: Int = 20) async throws -> (posts: [HeyPost], rawCount: Int) {
        await AuthStore.shared.waitUntilReady()
        let viewerId = AuthStore.shared.userId
        async let normalRequest = fetchUserPostPage(userId: userId, viewerId: viewerId,
                                                    offset: offset, limit: limit, postType: 1)
        async let articleRequest = fetchUserPostPage(userId: userId, viewerId: viewerId,
                                                     offset: offset, limit: limit, postType: 2)
        let normal = try await normalRequest
        // 两类内容并行读取；文章接口不可用时仍保留普通动态。
        let articles = (try? await articleRequest) ?? []
        var seen = Set<String>()
        let posts = (normal + articles).compactMap { item -> HeyPost? in
            let link = item.dict("link") ?? item.dict("link_info") ?? item.dict("post")
                ?? item.dict("info") ?? item
            guard let post = parsePost(link), seen.insert(post.id).inserted else { return nil }
            return post
        }.sorted { ($0.publishedAt ?? 0) > ($1.publishedAt ?? 0) }
        // 普通动态和文章各自使用相同分页偏移；向列表模型返回固定步长。
        let rawCount = normal.isEmpty && articles.isEmpty ? 0 : limit
        return (posts, rawCount)
    }

    private func fetchUserPostPage(userId: String, viewerId: String, offset: Int,
                                   limit: Int, postType: Int) async throws -> [[String: Any]] {
        var p: [(String, String)] = [("userid", userId), ("offset", String(offset)),
                                     ("limit", String(limit)), ("post_type", String(postType)),
                                     ("app", "heybox")]
        if postType == 2 { p.append(("list_type", "article")) }
        // heybox_id 标识当前查看者，userid 是主页所属用户。
        p += webParams(uid: viewerId)
        let root = try await request(path: "/bbs/web/profile/post/links", query: p)
        let result = root.dict("result") ?? root
        return dictArray(in: result, keys: ["post_links", "links", "list", "items", "posts"])
    }

    func setUserFollow(userId: String, follow: Bool) async throws {
        guard !userId.isEmpty, userId != AuthStore.shared.userId else { return }
        let path = follow ? "/bbs/app/profile/follow/user" : "/bbs/app/profile/follow/user/cancel"
        try await write(path: path, form: [("following_id", userId)])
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
        let result = root.dict("result") ?? root
        let items = dictArray(in: result, keys: ["list", "users", "user_list", "follow_list", "fans_list", "following_list", "follower_list", "items"])
        let users = items.compactMap { item -> HeyUser? in
            let u = item.dict("user") ?? item.dict("user_info") ?? item.dict("user_profile") ?? item.dict("info") ?? item
            let name = u.str("username").nonEmpty ?? u.str("nickname").nonEmpty
                ?? u.str("user_name").nonEmpty ?? u.str("name").nonEmpty ?? u.str("display_name")
            guard !name.isEmpty else { return nil }
            let id = u.str("userid").nonEmpty ?? u.str("user_id").nonEmpty ?? u.str("heybox_id").nonEmpty
                ?? u.str("uid").nonEmpty ?? u.str("id").nonEmpty
                ?? item.str("following_id").nonEmpty ?? item.str("follower_id").nonEmpty ?? name
            let avatar = u.str("avatar").nonEmpty ?? u.str("avatar_url").nonEmpty
                ?? u.dict("user_info")?.str("avatar") ?? ""
            let level = u.dict("level_info")?.int("level") ?? u.int("level")
            return HeyUser(id: id, name: name, avatar: httpsURL(avatar), level: level)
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
        let result = root.dict("result") ?? root
        let items = dictArray(in: result, keys: ["links", "list", "items", "favour_links", "favorite_links", "favourite_links", "link_list"])
        let posts = items.compactMap { item -> HeyPost? in
            let link = item.dict("link") ?? item.dict("link_info") ?? item.dict("post")
                ?? item["item"] as? [String: Any] ?? item
            return parsePost(link)
        }
        return (posts, items.count)
    }

    // MARK: - 分区（话题 / 社区）与游戏

    /// 官网游戏分区先用 appid 请求菜单，再从 link 菜单取得帖子 topic_id。
    func fetchGameTopicID(gameId: String) async throws -> String? {
        let root = try await request(path: "/bbs/app/topic/menu", query: publicCommunityParams() + [
            ("appid", gameId), ("app", "heybox"), ("device_id", deviceId)
        ])
        guard root.str("status") == "ok" else {
            throw APIError.server(root.str("msg").nonEmpty ?? "获取游戏分区失败")
        }
        guard let result = root.dict("result") else { throw APIError.badResponse }
        func validID(_ value: String) -> String? {
            value.isEmpty || value == "0" || value == "-1" ? nil : value
        }
        let menus = result["menu"] as? [[String: Any]] ?? []
        if let postsMenu = menus.first(where: { $0.str("type") == "link" }),
           let id = validID(postsMenu.str("topic_id")) {
            return id
        }
        return validID(result.dict("topic")?.str("topic_id") ?? "")
    }

    /// 分区帖子使用服务器默认顺序，并携带分页游标。
    func fetchTopicFeed(topicId: String, gameId: String? = nil, offset: Int, limit: Int = 20,
                        lastval: String = "") async throws -> (posts: [HeyPost], rawCount: Int, lastval: String) {
        var p: [(String, String)] = [("topic_id", topicId), ("offset", String(offset)), ("limit", String(limit)),
                                     ("pull", "0"), ("dw", "304"), ("lastval", lastval), ("app", "heybox")]
        p += publicCommunityParams()
        p += [("device_id", deviceId)]
        let root = try await request(path: "/bbs/app/topic/feeds", query: p)
        guard root.str("status") == "ok" else { throw APIError.server(root.str("msg").nonEmpty ?? "获取分区帖子失败") }
        guard let result = root.dict("result") else { throw APIError.badResponse }
        let items = dictArray(in: result, keys: ["links", "list", "items"])
        let posts = items.compactMap { item -> HeyPost? in
            let link = item.dict("link") ?? item
            guard let post = parsePost(link) else { return nil }
            return postBelongsToTopic(item: item, link: link, sections: post.sections,
                                      topicId: topicId, gameId: gameId) ? post : nil
        }
        return (posts, items.count, result.str("lastval"))
    }

    /// 官网折扣游戏列表；列表本身已经包含游戏字段与价格，不走社区分区目录。
    func fetchGameCatalog(offset: Int, limit: Int = 20) async throws -> (items: [GameCatalogItem], rawCount: Int) {
        var p: [(String, String)] = [("show_type", "discount"), ("limit", String(limit)),
                                     ("offset", String(offset))]
        p += publicWebsiteParams()
        let root = try await request(path: "/game/web/all_recommend/games/", query: p)
        guard let result = root.dict("result") else { throw APIError.badResponse }
        let rows = result["list"] as? [[String: Any]] ?? []
        let games = rows.compactMap { row -> GameCatalogItem? in
            let appID = ["appid", "steam_appid", "game_id"].lazy
                .map { row.str($0) }.first { !$0.isEmpty && $0 != "0" && $0 != "-1" }
            guard let appID else { return nil }
            let info = parseGame(row)
            guard !info.name.isEmpty else { return nil }
            let parsed = parseGameItem(row)
            let topicId = parsed?.topicId
            let section = PostSection(id: topicId ?? "game-\(appID)", topicId: topicId, name: info.name,
                                      icon: info.image, gameId: appID, supportedPlatforms: info.supportedPlatforms,
                                      gameType: row.str("game_type").nonEmpty?.lowercased())
            return GameCatalogItem(appID: appID, info: info, section: section)
        }
        return (games, rows.count)
    }

    func searchTopics(query: String, offset: Int, limit: Int = 20) async throws -> (topics: [PostSection], rawCount: Int) {
        // 分区选择有独立搜索接口。该接口不分页，搜索结果页把它作为单页数据源。
        guard offset == 0 else { return ([], 0) }
        let userId = AuthStore.shared.userId
        var dedicatedError: Error?
        if !userId.isEmpty {
            var p: [(String, String)] = [("q", query), ("heybox_id", userId), ("app", "heybox")]
            p += mobileParams(uid: nil)
            p += [("device_id", deviceId)]
            do {
                let root = try await request(path: "/bbs/app/api/post_editor/topic_selection/search", query: p)
                let result = root.dict("result") ?? root
                let rows = dictArray(in: result, keys: ["search_result", "topics", "topic_list", "list", "items"])
                let topics = uniqueSections(rows.compactMap { parseTopicSearchItem($0) })
                if !topics.isEmpty { return (topics, rows.count) }
            } catch {
                dedicatedError = error
            }
        }

        // 兼容未登录或不同版本没有分区选择接口的情况，综合搜索结果也可能混有分区。
        var fallbackError: Error?
        var fallbackSucceeded = false
        for searchType in ["topic", "space", "general"] {
            var p: [(String, String)] = [("q", query), ("search_type", searchType), ("sort_filter", "default"),
                                         ("is_pull_down", "0"), ("offset", String(offset)), ("limit", String(limit)),
                                         ("app", "heybox")]
            p += webParams()
            p += [("device_id", deviceId)]
            do {
                let root = try await request(path: "/bbs/app/api/general/search/v1", query: p)
                guard let result = root.dict("result") else { continue }
                fallbackSucceeded = true
                let items = dictArray(in: result, keys: ["items", "topics", "spaces", "list"])
                let topics = uniqueSections(items.compactMap { item -> PostSection? in
                    let type = searchResultType(item)
                    if isGameSearchType(type) { return parseSearchGameItem(item) }
                    guard type.isEmpty || ["topic", "space", "section", "community"].contains(type) else { return nil }
                    return parseTopicSearchItem(item)
                })
                if !topics.isEmpty { return (topics, items.count) }
            } catch {
                fallbackError = fallbackError ?? error
            }
        }
        if fallbackSucceeded { return ([], 0) }
        if let error = fallbackError ?? dedicatedError { throw error }
        return ([], 0)
    }

    /// 游戏资料接口使用游戏目录 ID（appids），不要传 topic_id。
    func fetchGameDetail(gameId: String, knownPlatforms: [String], gameType: String? = nil) async throws -> GameInfo {
        if gameType?.lowercased() == "console" {
            let detail = try await fetchWebsiteGameDetail(gameId: gameId, gameType: "console")
            var info = parseGame(detail)
            info.supportedPlatforms = GamePlatforms.merge(info.supportedPlatforms, knownPlatforms)
            return info
        }

        var p: [(String, String)] = [("appids", gameId), ("game_type", "pc"), ("app", "heybox")]
        p += mobileParams(uid: nil)
        p += [("device_id", deviceId)]
        let root = try await request(path: "/game/get_game_infos/", query: p)
        guard let result = root.dict("result") else { throw APIError.badResponse }
        let rows = result["base_infos"] as? [[String: Any]] ?? []
        guard let game = rows.first(where: { row in
            ["steam_appid", "appid", "app_id", "game_id"].contains { row.str($0) == gameId }
        }) else {
            throw APIError.server("游戏资料接口没有返回对应游戏（appid=\(gameId)）")
        }
        var info = parseGame(game)
        info.supportedPlatforms = GamePlatforms.merge(info.supportedPlatforms, GamePlatforms.parse([result]), knownPlatforms)
        guard !info.name.isEmpty else {
            throw APIError.server("游戏资料不完整（appid=\(gameId)）")
        }
        return info
    }

    /// 慢速补充接口在基础资料显示后并行请求，避免简介或 Steam 接口拖住详情首屏。
    func fetchGameDetailSupplement(gameId: String, gameType: String? = nil) async -> GameSupplement {
        guard gameType?.lowercased() != "console" else { return GameSupplement() }
        async let introduction = fetchGameIntroductionSupplement(gameId: gameId)
        async let website = fetchWebsiteGameSupplement(gameId: gameId)
        async let steam = fetchSteamGameSupplement(appID: gameId)
        let (introData, websiteData, steamData) = await (introduction, website, steam)

        var combined = GameSupplement()
        for item in [introData, websiteData, steamData] {
            if let summary = item.summary, summary.count > (combined.summary?.count ?? 0) {
                combined.summary = summary
            }
            combined.supportedPlatforms += item.supportedPlatforms
        }
        // 同一款游戏会在多个接口重复返回同一组画面；Steam 原图优先，只选一个来源。
        combined.screenshots = [steamData, introData, websiteData]
            .first(where: { !$0.screenshots.isEmpty })?.screenshots ?? []
        combined.supportedPlatforms = GamePlatforms.merge(combined.supportedPlatforms)
        return combined
    }

    private func fetchGameIntroductionSupplement(gameId: String) async -> GameSupplement {
        var query: [(String, String)] = [("steam_appid", gameId), ("return_json", "1")]
        query += mobileParams(uid: nil)
        query += [("device_id", deviceId)]
        guard let root = try? await request(path: "/game/game_introduction/", query: query),
              let result = root.dict("result") else { return GameSupplement() }
        let info = parseGame(result)
        return GameSupplement(summary: info.summary.nonEmpty, screenshots: info.screenshots,
                              supportedPlatforms: GamePlatforms.merge(info.supportedPlatforms,
                                                                     GamePlatforms.parse([result])))
    }

    private func fetchWebsiteGameSupplement(gameId: String) async -> GameSupplement {
        guard let detail = try? await fetchWebsiteGameDetail(gameId: gameId, gameType: "pc") else {
            return GameSupplement()
        }
        let info = parseGame(detail)
        return GameSupplement(summary: info.summary.nonEmpty, screenshots: info.screenshots,
                              supportedPlatforms: GamePlatforms.merge(info.supportedPlatforms,
                                                                     GamePlatforms.parse([detail])))
    }

    /// 官网详情页按平台分流；console 页面返回 platforms / platforms_list，供平台图标解析。
    private func fetchWebsiteGameDetail(gameId: String, gameType: String) async throws -> [String: Any] {
        let path: String
        var query: [(String, String)]
        if gameType == "console" {
            path = "/game/console/get_game_detail/"
            query = [("appid", gameId), ("platf", "console")]
        } else {
            path = "/game/get_game_detail/"
            query = [("steam_appid", gameId)]
        }
        query += publicWebsiteParams()
        let root = try await request(path: path, query: query)
        guard let result = root.dict("result") else { throw APIError.badResponse }
        return result
    }

    /// 小黑盒详情不完整时，从 Steam 商店详情补简介和画面图；只接受数字 App ID。
    private func fetchSteamGameSupplement(appID: String) async -> GameSupplement {
        guard !appID.isEmpty, appID.count <= 12, appID.allSatisfy({ $0.isNumber }) else {
            return GameSupplement()
        }
        var components = URLComponents(string: "https://store.steampowered.com/api/appdetails")!
        components.queryItems = [URLQueryItem(name: "appids", value: appID),
                                 URLQueryItem(name: "l", value: "schinese")]
        guard let url = components.url else { return GameSupplement() }
        var request = URLRequest(url: url, timeoutInterval: 12)
        request.httpShouldHandleCookies = false
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        guard let (data, response) = try? await URLSession.shared.data(for: request) else {
            return GameSupplement()
        }
        guard let http = response as? HTTPURLResponse,
              (200..<300).contains(http.statusCode), data.count <= 3_000_000,
              let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let result = root[appID] as? [String: Any], result["success"] as? Bool == true,
              let details = result["data"] as? [String: Any] else { return GameSupplement() }

        var summary: String?
        for key in ["about_the_game", "detailed_description", "short_description"] {
            guard let raw = details[key] as? String else { continue }
            let text = HTMLText.plain(raw)
            if !text.isEmpty { summary = text; break }
        }
        let screenshots = (details["screenshots"] as? [[String: Any]] ?? [])
            .compactMap { httpsURL($0.str("path_full").nonEmpty ?? $0.str("path_thumbnail")) }
        return GameSupplement(summary: summary, screenshots: uniqueGameScreenshotURLs(screenshots))
    }

    // MARK: - 互动（点赞 / 收藏 / 评论）

    /// 契约核对自官网 safe-route-DFfV0Kou.js（2026-12-15）。
    /// result 是原因字符串数组；提交时原样传回，不使用本地编造的原因编号。
    /// 必须传当前 link_id：服务器据此返回所属分区的原因（含“情投一盒”等专属选项）。
    /// 不使用分区名称推测原因，也不在不同帖子之间复用原因列表。
    func fetchPostReportReasons(linkId: String, commentId: String? = nil) async throws -> [String] {
        await AuthStore.shared.waitUntilReady()
        guard AuthStore.shared.isLoggedIn else { throw APIError.notLoggedIn }
        var extra: [(String, String)] = [("type", "report"), ("object_type", commentId == nil ? "link" : "comment"),
                                         ("link_id", linkId)]
        if let commentId { extra.append(("comment_id", commentId)) }
        let root = try await request(path: reportReasonsPath,
                                     query: webParams(version: "3.0", uid: AuthStore.shared.userId) + extra)
        guard root.str("status") == "ok" else {
            throw APIError.server(root.str("msg").nonEmpty ?? "获取举报原因失败")
        }
        guard let values = root["result"] as? [String] else { throw APIError.badResponse }
        var seen = Set<String>()
        let reasons = values.filter { !HTMLText.plain($0).isEmpty && seen.insert($0).inserted }
        guard !reasons.isEmpty else { throw APIError.server("小黑盒暂未提供举报原因，请稍后重试") }
        return reasons
    }

    /// 仅在服务器明确返回 status=ok 后返回；沿用签名、Cookie 和 POST 不自动重试机制。
    func reportPost(linkId: String, reason: String, description: String) async throws {
        guard !linkId.isEmpty, !reason.isEmpty else { throw APIError.server("请选择举报原因") }
        guard description.count <= 500 else { throw APIError.server("举报说明最多 500 字") }
        try await write(path: linkReportPath, form: [
            ("object_type", "link"), ("link_id", linkId), ("comment_id", ""),
            ("report_reason", reason), ("report_desc", description)
        ])
    }

    /// 评论举报：接口与帖子举报相同，object_type=comment 并带 comment_id（未实测）。
    func reportComment(linkId: String, commentId: String, reason: String, description: String) async throws {
        guard !commentId.isEmpty, !reason.isEmpty else { throw APIError.server("请选择举报原因") }
        guard description.count <= 500 else { throw APIError.server("举报说明最多 500 字") }
        try await write(path: "/bbs/app/comment/report", form: [
            ("object_type", "comment"), ("link_id", linkId), ("comment_id", commentId),
            ("report_reason", reason), ("report_desc", description)
        ])
    }

    /// 点赞后回读服务器上的评论状态（前 3 页，含预览回复）；找不到时返回 nil。
    func fetchCommentState(linkId: String, commentId: String) async -> (liked: Bool, likes: Int)? {
        for page in 1...3 {
            guard let list = try? await fetchComments(linkId: linkId, page: page), !list.isEmpty else { return nil }
            for parent in list {
                for c in [parent] + parent.children where c.id == commentId { return (c.isLiked, c.likes) }
            }
        }
        return nil
    }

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
    func createComment(linkId: String, text: String, rootId: String, replyId: String,
                       imageData: Data? = nil) async throws {
        await AuthStore.shared.waitUntilReady()
        guard AuthStore.shared.isLoggedIn else { throw APIError.notLoggedIn }
        guard text.count <= 1000 else { throw APIError.server("评论太长（最多 1000 字）") }
        guard !text.trimmed.isEmpty || imageData != nil else { throw APIError.server("评论内容或图片至少填写一项") }
        try throttleComment()
        let imageURL: URL?
        if let imageData { imageURL = try await uploadCommentImage(imageData) }
        else { imageURL = nil }
        let form: [(String, String)] = [
            ("is_cy", "0"), ("link_id", linkId), ("text", text),
            ("root_id", rootId.isEmpty ? "-1" : rootId),
            ("reply_id", replyId.isEmpty ? "-1" : replyId)
        ] + (imageURL.map { [("imgs", $0.absoluteString)] } ?? [])
        do {
            try await write(path: commentCreatePath, form: form)
        } catch let e as APIError {
            if case .server(let m) = e, m.contains("缺失"), RndSigner.rnd(path: "", time: "", nonce: "") == nil {
                throw APIError.server(m + "\n（网页端发评论还需要 _rnd 签名，见 RndSigner.swift）")
            }
            throw e
        }
    }

    private func signedWrite(path: String, extraQuery: [(String, String)] = [],
                             form: [(String, String)]) async throws -> [String: Any] {
        await AuthStore.shared.waitUntilReady()
        guard !AuthStore.cookie.isEmpty else { throw APIError.notLoggedIn }
        // Match the captured v0.3.0 write envelope (web client, logged-in
        // heybox_id, and x_client_version); the later mobile parameter set differed.
        let q: [(String, String)] = [
            ("app", "heybox"), ("heybox_id", AuthStore.shared.userId), ("os_type", "web"),
            ("x_app", "heybox_website"), ("x_client_type", "web"), ("x_os_type", "Windows"),
            ("x_client_version", ""), ("client_type", "web"), ("web_version", "3.0"),
            ("version", apiVersion)
        ]

        let root = try await request(path: path, query: q + extraQuery, form: form)
        let status = root.str("status")
        if status != "ok" { throw APIError.server("\(status) \(root.str("msg"))") }
        return root
    }

    private func write(path: String, form: [(String, String)]) async throws {
        _ = try await signedWrite(path: path, form: form)
    }

    private func uploadCommentImage(_ data: Data) async throws -> URL {
        guard data.count <= 5_000_000, let image = UIImage(data: data) else {
            throw APIError.server("图片无法读取或超过 5 MB")
        }
        let width = Int(image.size.width * image.scale)
        let height = Int(image.size.height * image.scale)
        let fileInfo: [String: Any] = ["name": "comment-\(UUID().uuidString).jpg", "mimetype": "image/jpeg",
                                       "fsize": data.count, "width": width, "height": height, "duration": 0]
        let infoData = try JSONSerialization.data(withJSONObject: [fileInfo], options: [.sortedKeys])
        let infoRoot = try await signedWrite(path: "/bbs/app/api/qcloud/cos/upload/info/v2", form: [
            ("file_infos", String(decoding: infoData, as: UTF8.self)), ("scope", "bbs"), ("need_cache", "0")
        ])
        guard let info = infoRoot.dict("result") else { throw APIError.badResponse }
        let keys = info["keys"] as? [String] ?? []
        guard let key = keys.first ?? info.str("key").nonEmpty,
              let bucket = info.str("bucket").nonEmpty else {
            throw APIError.server("图片上传初始化信息不完整")
        }
        let region = info.str("region").nonEmpty ?? "ap-shanghai"
        guard bucket.range(of: "^[A-Za-z0-9-]+$", options: .regularExpression) != nil,
              region.range(of: "^[A-Za-z0-9-]+$", options: .regularExpression) != nil else {
            throw APIError.server("图片上传目标无效")
        }

        let keysJSON = try JSONSerialization.data(withJSONObject: [key], options: [.sortedKeys])
        let mimeJSON = try JSONSerialization.data(withJSONObject: ["image/jpeg"], options: [.sortedKeys])
        let tokenRoot = try await signedWrite(path: "/bbs/app/api/qcloud/cos/upload/token/v2", form: [
            ("bucket", bucket), ("keys", String(decoding: keysJSON, as: UTF8.self)),
            ("mimetypes", String(decoding: mimeJSON, as: UTF8.self)), ("is_multipart_upload", "0")
        ])
        guard let token = tokenRoot.dict("result"), let credentials = token.dict("credentials") else {
            throw APIError.server("没有取得图片上传授权")
        }
        let secretId = credentials.str("tmpSecretId")
        let secretKey = credentials.str("tmpSecretKey")
        let sessionToken = credentials.str("sessionToken")
        guard !secretId.isEmpty, !secretKey.isEmpty, !sessionToken.isEmpty else {
            throw APIError.server("图片上传授权信息不完整")
        }

        let host = "\(bucket).cos.\(region).myqcloud.com"
        let objectPath = "/" + key.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let headers = ["Host": host, "Content-Type": "image/jpeg", "x-cos-security-token": sessionToken]
        let start = token.int("startTime") > 0 ? token.int("startTime") : Int(Date().timeIntervalSince1970) - 60
        let end = token.int("expiredTime") > 0 ? token.int("expiredTime") : Int(Date().timeIntervalSince1970) + 300
        let authorization = cosAuthorization(secretId: secretId, secretKey: secretKey, path: objectPath,
                                             headers: headers, startTime: start, endTime: end)
        let encodedPath = objectPath.addingPercentEncoding(withAllowedCharacters: CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~/")) ?? objectPath
        guard let url = URL(string: "https://\(host)\(encodedPath)"), url.host == host else { throw APIError.badResponse }
        var request = URLRequest(url: url, timeoutInterval: 45)
        request.httpMethod = "PUT"
        request.httpBody = data
        request.setValue("image/jpeg", forHTTPHeaderField: "Content-Type")
        request.setValue(sessionToken, forHTTPHeaderField: "x-cos-security-token")
        request.setValue(authorization, forHTTPHeaderField: "Authorization")
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        let uploadSession = URLSession(configuration: configuration, delegate: COSRedirectGuard(host: host), delegateQueue: nil)
        defer { uploadSession.finishTasksAndInvalidate() }
        let (_, response) = try await uploadSession.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw APIError.server("图片上传失败（HTTP \((response as? HTTPURLResponse)?.statusCode ?? 0)）")
        }
        let callbackKeys = try JSONSerialization.data(withJSONObject: [key], options: [.sortedKeys])
        let callback = try await signedWrite(path: "/bbs/app/api/qcloud/cos/upload/callback/v2",
                                             extraQuery: [("is_finished", "true")],
                                             form: [("keys", String(decoding: callbackKeys, as: UTF8.self))])
        let result = callback.dict("result") ?? [:]
        let urls = (result["preview_urls"] as? [String]) ?? (result["thumbs"] as? [String]) ?? []
        guard let value = urls.first, let finalURL = URL(string: value), finalURL.scheme == "https" else {
            throw APIError.server("图片上传完成，但没有返回图片地址")
        }
        return finalURL
    }

    private func cosAuthorization(secretId: String, secretKey: String, path: String,
                                  headers: [String: String], startTime: Int, endTime: Int) -> String {
        let keyTime = "\(startTime);\(endTime)"
        let normalized = headers.mapValues { $0.trimmingCharacters(in: .whitespacesAndNewlines)
            .split(whereSeparator: \.isWhitespace).joined(separator: " ") }
        let keys = normalized.keys.map { $0.lowercased() }.sorted()
        let signedHeaders = keys.joined(separator: ";")
        let httpHeaders = keys.map { key in
            let value = normalized.first(where: { $0.key.lowercased() == key })?.value ?? ""
            let encoded = value.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "-_.~"))) ?? value
            return "\(key)=\(encoded)"
        }.joined(separator: "&")
        let encodedPath = path.addingPercentEncoding(withAllowedCharacters: CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~/")) ?? path
        let httpString = ["put", encodedPath, "", httpHeaders, ""].joined(separator: "\n")
        let signKey = hmacSHA1(key: Data(secretKey.utf8), value: keyTime)
        let stringToSign = ["sha1", keyTime, sha1Hex(Data(httpString.utf8)), ""].joined(separator: "\n")
        let signature = hmacSHA1(key: Data(signKey.utf8), value: stringToSign)
        return "q-sign-algorithm=sha1&q-ak=\(secretId)&q-sign-time=\(keyTime)&q-key-time=\(keyTime)&q-header-list=\(signedHeaders)&q-url-param-list=&q-signature=\(signature)"
    }

    private func hmacSHA1(key: Data, value: String) -> String {
        let code = HMAC<Insecure.SHA1>.authenticationCode(for: Data(value.utf8), using: SymmetricKey(data: key))
        return Data(code).map { String(format: "%02x", $0) }.joined(separator: "")
    }

    private func sha1Hex(_ data: Data) -> String {
        Insecure.SHA1.hash(data: data).map { String(format: "%02x", $0) }.joined()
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
    let metricSources = [item, item.dict("stat") ?? [:], item.dict("stats") ?? [:],
                         item.dict("link_info") ?? [:], item.dict("hot_info") ?? [:]]
    func metric(_ keys: [String]) -> Double? {
        for source in metricSources {
            for key in keys {
                if let value = Double(source.str(key)) { return value }
            }
        }
        return nil
    }
    let likes = metric(["link_award_num", "support_num", "like_num", "likes", "like_count", "support_count"]) ?? 0
    let comments = metric(["comment_num", "comment_count", "reply_num"]) ?? 0
    let forwards = metric(["forward_num", "share_num", "forward_count", "share_count"]) ?? 0
    let explicitHeat = metric(["popularity_score", "hot_score", "heat_score", "heat_value"])
    var publishedAt = metric(["create_at", "created_at", "create_time", "publish_time", "timestamp", "dateline"])
    if let timestamp = publishedAt, timestamp > 1_000_000_000_000 { publishedAt = timestamp / 1000 }
    if publishedAt == nil {
        let timeText = metricSources.lazy
            .flatMap { source in ["create_at", "created_at", "create_time", "publish_time", "timestamp", "dateline"].map { source.str($0) } }
            .first { !$0.isEmpty }
        if let timeText {
            publishedAt = ISO8601DateFormatter().date(from: timeText)?.timeIntervalSince1970
        }
    }
    return HeyPost(
        linkId: linkId,
        title: title,
        author: user?.str("username").nonEmpty ?? "匿名",
        avatar: httpsURL(user?.str("avatar")),
        summary: desc,
        images: imageList(item),
        isArticle: item.int("use_concept_type", 1) == 0,
        sections: postSections(item),
        authorId: user?.str("userid").nonEmpty ?? user?.str("heybox_id").nonEmpty ?? user?.str("user_id").nonEmpty,
        publishedAt: publishedAt,
        popularityScore: explicitHeat ?? likes + comments * 2 + forwards * 3
    )
}

private func postSections(_ item: [String: Any]) -> [PostSection] {
    var rows = item["topics"] as? [[String: Any]] ?? []
    for key in ["topic", "section", "community"] {
        if let value = item.dict(key) { rows.append(value) }
    }
    var sections = rows.compactMap { parseSection($0) }
    if sections.isEmpty, let direct = parseSection(item) { sections.append(direct) }
    var seen = Set<String>()
    return sections.filter { seen.insert($0.topicId ?? $0.id).inserted }
}

private func postBelongsToTopic(item: [String: Any], link: [String: Any], sections: [PostSection],
                                topicId: String, gameId: String?) -> Bool {
    var sources = [item, link]
    for source in [item, link] {
        for key in ["topic", "section", "community", "game", "game_info"] {
            if let nested = source.dict(key) { sources.append(nested) }
        }
        for key in ["topics", "topic_list", "sections"] {
            sources += source[key] as? [[String: Any]] ?? []
        }
    }

    var topicIds = Set<String>()
    var gameIds = Set<String>()
    for source in sources {
        for key in ["topic_id", "topicid", "space_id", "section_id"] {
            let value = source.str(key)
            if !value.isEmpty, value != "0", value != "-1" { topicIds.insert(value) }
        }
        for key in ["steam_appid", "steam_app_id", "appid", "app_id", "game_id", "gameid", "game_appid", "gid"] {
            let value = source.str(key)
            if !value.isEmpty, value != "0", value != "-1" { gameIds.insert(value) }
        }
    }

    let matches = sections.contains { $0.topicId == topicId || (gameId != nil && $0.gameId == gameId) }
        || topicIds.contains(topicId)
        || (gameId.map { gameIds.contains($0) } ?? false)
    let hasRelationshipMetadata = !sections.isEmpty || !topicIds.isEmpty || !gameIds.isEmpty
    if hasRelationshipMetadata { return matches }
    // 此处处理的是已带明确 topic_id 的分区接口。未重复携带关系字段的帖子
    // 仍属于该接口返回的分区，不能因缺少 game_id 而把整页游戏帖子过滤掉。
    return true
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
    let sources = [d, d.dict("info") ?? [:], d.dict("topic") ?? [:], d.dict("space") ?? [:],
                   d.dict("section") ?? [:], d.dict("community") ?? [:], d.dict("data") ?? [:],
                   d.dict("game") ?? [:], d.dict("game_info") ?? [:], d.dict("game_detail") ?? [:],
                   d.dict("app") ?? [:]]
    let topicSources = Array(sources.prefix(7))
    func firstValue(_ keys: [String], in sources: [[String: Any]]) -> String? {
        for source in sources {
            for key in keys {
                if let value = source.str(key).nonEmpty { return value }
            }
        }
        return nil
    }
    let name = HTMLText.plain(firstValue(["name", "topic_name", "topicName", "space_name", "game_name", "title"], in: sources) ?? "")
    let explicitId = firstValue(["topic_id", "topicId", "topicid", "space_id", "spaceId"], in: sources)
    // 部分分区搜索结果使用 {id, name}，但帖子搜索条目常用 {id, title}。
    let genericId = topicSources.contains(where: { $0.firstKey(["name", "topic_name", "topicName", "space_name"]) != nil })
        ? firstValue(["id"], in: topicSources) : nil
    let topicId = explicitId ?? genericId ?? ""
    guard !topicId.isEmpty, topicId != "0", !name.isEmpty else { return nil }
    var gameId: String?
    let gameSources = sources
    outer: for src in gameSources {
        for k in ["steam_appid", "steamAppid", "steam_app_id", "steamAppId", "appid", "app_id",
                  "appId", "game_id", "gameId", "game_appid", "game_app_id", "gameid", "gid"] {
            let v = src.str(k)
            if !v.isEmpty, v != "0", v != "-1" { gameId = v; break outer }
        }
    }
    let icon = ["pic_url", "icon", "img", "image", "cover", "topic_icon", "topic_pic"]
        .lazy.flatMap { key in sources.map { $0.str(key) } }
        .compactMap { httpsURL($0) }.first
    let gameType = firstValue(["game_type", "gameType", "platf"], in: sources)?.lowercased()
    return PostSection(id: topicId, topicId: topicId, name: name, icon: icon, gameId: gameId,
                       supportedPlatforms: gameId == nil ? nil : GamePlatforms.parse(sources), gameType: gameType)
}

private func parseTopicSearchItem(_ item: [String: Any], depth: Int = 0) -> PostSection? {
    if isGameSearchType(searchResultType(item)), let game = parseSearchGameItem(item) { return game }
    if let section = parseSection(item) { return section }
    guard depth < 3 else { return nil }
    for key in ["info", "topic", "space", "section", "community", "data", "item",
                "game", "game_info", "game_detail", "app"] {
        if let nested = item.dict(key), let section = parseTopicSearchItem(nested, depth: depth + 1) {
            return section
        }
    }
    return nil
}

private func uniqueSections(_ sections: [PostSection]) -> [PostSection] {
    var seen = Set<String>()
    return sections.filter { section in
        seen.insert(section.topicId ?? section.id).inserted
    }
}

private func searchResultType(_ item: [String: Any]) -> String {
    let sources = [item, item.dict("info") ?? [:], item.dict("data") ?? [:], item.dict("result") ?? [:]]
    return sources.lazy
        .flatMap { source in ["type", "item_type", "result_type", "object_type", "data_type"].map { source.str($0) } }
        .first { !$0.isEmpty }?.lowercased() ?? ""
}

private func isGameSearchType(_ type: String) -> Bool {
    ["game", "app", "steam_game", "console_game"].contains(type) || type.contains("game")
}

/// 搜索接口有时把游戏结果作为通用条目返回，id 只在「游戏」类型下才可作为游戏 ID。
private func parseSearchGameItem(_ item: [String: Any]) -> PostSection? {
    guard let parsed = parseGameItem(item) ?? parseSection(item) else { return nil }
    if parsed.gameId != nil { return parsed }

    let sources = [item, item.dict("info") ?? [:], item.dict("game") ?? [:],
                   item.dict("game_info") ?? [:], item.dict("game_detail") ?? [:], item.dict("app") ?? [:]]
    let gameIdKeys = ["steam_appid", "steamAppid", "steam_app_id", "steamAppId", "appid", "app_id",
                      "appId", "game_id", "gameId", "game_appid", "game_app_id", "gameid", "gid", "id"]
    let gameId = sources.lazy
        .flatMap { source in gameIdKeys.map { source.str($0) } }
        .first { !$0.isEmpty && $0 != "0" && $0 != "-1" }
    guard let gameId else { return parsed }

    return PostSection(id: parsed.topicId ?? "game-\(gameId)", topicId: parsed.topicId,
                       name: parsed.name, icon: parsed.icon, gameId: gameId,
                       supportedPlatforms: parsed.supportedPlatforms ?? GamePlatforms.parse(sources),
                       gameType: parsed.gameType)
}

/// 搜索结果里的一个游戏
private func parseGameItem(_ g: [String: Any]) -> PostSection? {
    let sources = [g, g.dict("info") ?? [:], g.dict("game") ?? [:], g.dict("game_info") ?? [:],
                   g.dict("game_detail") ?? [:], g.dict("topic") ?? [:], g.dict("section") ?? [:]]
    func firstString(_ keys: [String]) -> String {
        for source in sources {
            for key in keys where !source.str(key).isEmpty { return source.str(key) }
        }
        return ""
    }
    let name = HTMLText.plain(firstString(["name", "game_name", "title", "topic_name"]))
    guard !name.isEmpty else { return nil }
    var gameId = ""
    for source in sources {
        for k in ["steam_appid", "steamAppid", "steam_app_id", "steamAppId", "appid", "app_id",
                  "appId", "game_id", "gameId", "game_appid", "game_app_id", "gameid", "gid"] {
            let v = source.str(k)
            if !v.isEmpty, v != "0", v != "-1" { gameId = v; break }
        }
        if !gameId.isEmpty { break }
    }
    let topicId = sources.lazy
        .flatMap { source in ["topic_id", "topicid"].map { source.str($0) } }
        .first { !$0.isEmpty && $0 != "0" && $0 != "-1" }
    if gameId.isEmpty, topicId == nil {
        let genericId = g.str("id")
        if !genericId.isEmpty, genericId != "0", genericId != "-1" { gameId = genericId }
    }
    let icon = sources.lazy.flatMap { source in
        ["image", "game_img", "cover", "header_image", "icon", "pic", "thumb"].map { source.str($0) }
    }.compactMap { httpsURL($0) }.first
    let gameType = firstString(["game_type", "gameType", "platf"]).lowercased().nonEmpty
    return PostSection(id: topicId ?? "game-\(gameId.isEmpty ? name : gameId)", topicId: topicId, name: name,
                       icon: icon, gameId: gameId.isEmpty ? nil : gameId,
                       supportedPlatforms: gameId.isEmpty ? nil : GamePlatforms.parse(sources), gameType: gameType)
}

/// 游戏详情：兼容简介字段直接返回、嵌套在字典或数组，以及 HTML 文本的情况。
private func gameSummaryText(_ value: Any, depth: Int = 0) -> String? {
    guard depth < 6 else { return nil }
    if let text = value as? String {
        let trimmed = text.trimmed
        if (trimmed.hasPrefix("{") || trimmed.hasPrefix("[")),
           let data = trimmed.data(using: .utf8),
           let nested = try? JSONSerialization.jsonObject(with: data) {
            return gameSummaryText(nested, depth: depth + 1)
        }
        let plain = HTMLText.plain(trimmed)
        return plain.isEmpty ? nil : plain
    }
    if let items = value as? [Any] {
        let text = items.compactMap { gameSummaryText($0, depth: depth + 1) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
        return text.isEmpty ? nil : text
    }
    guard let dictionary = value as? [String: Any] else { return nil }

    let textKeys = ["about_the_game", "detailed_description", "product_intro", "product_introduction",
                    "product_description", "game_introduction", "game_introduction_text", "game_intro",
                    "game_intro_text", "short_description", "brief_description",
                    "description", "game_description", "description_text",
                    "desc", "intro", "introduction", "summary", "content", "text", "value",
                    "zh-cn", "zh_cn", "schinese", "en-us", "en_us"]
    let textCandidates = textKeys.compactMap { key in
        dictionary[key].flatMap { gameSummaryText($0, depth: depth + 1) }
    }
    let nestedCandidates = ["game", "game_detail", "game_info", "info", "data", "result", "base_info", "base_infos"]
        .compactMap { key in dictionary[key].flatMap { gameSummaryText($0, depth: depth + 1) } }
    return (textCandidates + nestedCandidates).max { $0.count < $1.count }
}

/// 游戏详情：字段名没有文档，按候选名依次找
private func parseGame(_ result: [String: Any]) -> GameInfo {
    let g = result.dict("game") ?? result.dict("game_detail") ?? result.dict("game_info") ?? result.dict("info") ?? result
    func pick(_ keys: [String]) -> String { keys.lazy.map { g.str($0) }.first { !$0.isEmpty } ?? "" }

    let name = HTMLText.plain(pick(["name", "game_name", "title", "name_en"]))
    let image = ["header_image", "header_img", "game_header", "libary_background", "library_background",
                 "image", "cover", "game_img", "head_image", "thumb", "game_thumb", "pic"]
        .lazy.compactMap { httpsURL(g.str($0)) }.first
    let summary = gameSummaryText(result) ?? ""

    var score = pick(["score", "game_score", "rating", "user_score"])
    if score.isEmpty, let s = g.dict("score_info") ?? g.dict("heybox_info") { score = s.str("score") }

    var tags: [String] = []
    func isUsefulGameTag(_ tag: String) -> Bool {
        let normalized = tag.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return normalized != "主机游戏" && !normalized.contains("steam")
    }
    for key in ["tags", "genres", "rich_tags", "categories", "game_tags", "tag"] {
        guard let arr = g[key] as? [Any] else { continue }
        for t in arr {
            if let s = t as? String, isUsefulGameTag(s) { tags.append(s) }
            else if let d = t as? [String: Any] {
                let n = d.str("name").nonEmpty ?? d.str("desc").nonEmpty ?? d.str("tag_name").nonEmpty ?? d.str("text")
                if !n.isEmpty, isUsefulGameTag(n) { tags.append(n) }
            }
        }
        if !tags.isEmpty { break }
    }

    var facts: [GameFact] = []
    func addFact(_ label: String, _ keys: [String]) {
        // 同时查游戏信息层和外层 result；列表元素可能是字符串或带 name 的字典
        for source in [g, result] {
            for k in keys {
                if let arr = source[k] as? [Any], !arr.isEmpty {
                    let values = arr.compactMap { item -> String? in
                        if let text = item as? String { return text.isEmpty ? nil : text }
                        if let d = item as? [String: Any] {
                            return d.str("name").nonEmpty ?? d.str("value").nonEmpty ?? d.str("text").nonEmpty
                                ?? d.str("company_name").nonEmpty ?? d.str("desc").nonEmpty
                        }
                        return nil
                    }
                    if !values.isEmpty { facts.append(GameFact(label: label, value: values.prefix(3).joined(separator: "、"))); return }
                }
                if let d = source[k] as? [String: Any],
                   let v = d.str("name").nonEmpty ?? d.str("value").nonEmpty ?? d.str("company_name").nonEmpty {
                    facts.append(GameFact(label: label, value: v)); return
                }
                let v = source.str(k)
                if !v.isEmpty { facts.append(GameFact(label: label, value: v)); return }
            }
        }
    }
    addFact("发行", ["release_date", "publish_date", "release_time"])
    addFact("开发商", ["developers", "developer", "developer_names", "developer_name", "develop_company", "dev_company"])
    addFact("发行商", ["publishers", "publisher", "publisher_names", "publisher_name", "publish_company", "pub_company"])

    func value(_ keys: [String], in dictionary: [String: Any]) -> String {
        for key in keys {
            let direct = dictionary.str(key)
            if !direct.isEmpty { return direct }
            if let nested = dictionary.dict(key) {
                let nestedValue = nested.str("final").nonEmpty ?? nested.str("current").nonEmpty ?? nested.str("price")
                if !nestedValue.isEmpty { return nestedValue }
            }
        }
        return ""
    }
    let steam = g.dict("price") ?? g.dict("steam_price_info") ?? [:]
    let box = g.dict("heybox_price") ?? g.dict("heyboxPrice") ?? [:]
    let steamPrice = value(["current", "current_price", "final"], in: steam).nonEmpty
        ?? value(["steam_price", "steam_current_price", "steam_final_price"], in: g).nonEmpty
    let directBoxPrice = value(["current", "current_price", "final", "price"], in: box).nonEmpty
        ?? value(["current_price", "final_price"], in: g).nonEmpty
    let boxPrice: String?
    if let directBoxPrice {
        boxPrice = directBoxPrice
    } else if box.flag(["is_game_price"]) == true, box.int("cost_coin") > 0 {
        boxPrice = String(format: "%.2f", Double(box.int("cost_coin")) / 1000)
    } else {
        boxPrice = nil
    }
    let isFree = g.flag(["is_free"]) == true || steam.flag(["is_free"]) == true
    let currentPrice = isFree ? "免费" : (boxPrice ?? steamPrice ?? "")
    let lowest = value(["lowest_price", "lowestPrice", "historical_low", "history_low", "lowest", "low_price"], in: steam)
        .nonEmpty ?? value(["lowest_price", "lowestPrice", "historical_low", "history_low", "lowest", "low_price"], in: box)
        .nonEmpty ?? value(["lowest_price", "lowestPrice", "historical_low", "history_low", "lowest", "low_price"], in: g)
    let discount = value(["discount", "discount_rate"], in: box).nonEmpty
        ?? value(["discount", "discount_rate"], in: steam).nonEmpty
        ?? value(["discount", "discount_rate", "price_status", "price_label"], in: g)
    let isLowest = steam.int("is_lowest") == 1 || box.int("is_lowest") == 1 || g.int("is_lowest") == 1
    let isSuperLowest = box.flag(["super_lowest"]) == true || steam.flag(["super_lowest"]) == true
    let directInitialPrice = value(["initial", "initial_price", "original_price"], in: box).nonEmpty
        ?? value(["initial", "initial_price", "original_price"], in: steam).nonEmpty
    let initialPrice = directInitialPrice ?? (box.flag(["is_game_price"]) == true && box.int("original_coin") > 0
        ? String(format: "%.2f", Double(box.int("original_coin")) / 1000) : nil)
    func displayPrice(_ price: String) -> String {
        guard !price.isEmpty, Double(price) != nil else { return price }
        return "¥\(price)"
    }
    func numericPrice(_ price: String) -> Double? {
        let normalized = price.replacingOccurrences(of: ",", with: "")
            .filter { $0.isNumber || $0 == "." }
        return Double(normalized)
    }
    let discountPercent = Double(discount.replacingOccurrences(of: "%", with: "")) ?? 0
    let priceWasReduced: Bool
    if let current = numericPrice(currentPrice), let initial = numericPrice(initialPrice ?? "") {
        priceWasReduced = current < initial
    } else {
        priceWasReduced = !currentPrice.isEmpty && (initialPrice.map { $0 != currentPrice } ?? false)
    }
    facts.append(GameFact(label: "当前价格", value: currentPrice.isEmpty ? "暂无价格信息" : displayPrice(currentPrice)))
    if !isFree, let initialPrice, !initialPrice.isEmpty, initialPrice != currentPrice {
        facts.append(GameFact(label: "原价", value: displayPrice(initialPrice)))
    }
    let priceStatus: String
    if isSuperLowest { priceStatus = "超史低" }
    else if isLowest { priceStatus = "史低" }
    else if !isFree && (discountPercent > 0 || priceWasReduced) {
        priceStatus = "折扣"
    }
    else { priceStatus = "" }
    if !priceStatus.isEmpty { facts.append(GameFact(label: "价格状态", value: priceStatus)) }
    if !lowest.isEmpty { facts.append(GameFact(label: "史低价格", value: displayPrice(lowest))) }
    if let boxPrice, let steamPrice {
        let pricesDiffer: Bool
        if let boxValue = numericPrice(boxPrice), let steamValue = numericPrice(steamPrice) {
            pricesDiffer = abs(boxValue - steamValue) > 0.001
        } else {
            pricesDiffer = boxPrice != steamPrice
        }
        if pricesDiffer { facts.append(GameFact(label: "Steam 价格", value: displayPrice(steamPrice))) }
    }

    return GameInfo(name: name, image: image, screenshots: gameScreenshotURLs(in: result),
                    score: score, tags: Array(tags.prefix(6)),
                    supportedPlatforms: GamePlatforms.parse([result]), facts: facts, summary: summary,
                    debug: "字段：" + g.keys.sorted().joined(separator: ","))
}

private func gameScreenshotURLs(in root: [String: Any]) -> [URL] {
    var urls: [URL] = []

    func imageURL(in value: Any, depth: Int = 0) -> URL? {
        guard depth <= 4 else { return nil }
        if let raw = value as? String { return httpsURL(raw) }
        guard let dictionary = value as? [String: Any] else { return nil }

        // 每个截图条目只取一个地址，优先原图；不把缩略图、预览图重复加入轮播。
        let priorities = ["pathfull", "pathoriginal", "urlfull", "urloriginal", "imageurl", "originalimage",
                          "fullimage", "pathlarge", "image", "img", "url", "src", "picture", "pic",
                          "paththumbnail", "thumbnail", "thumb"]
        let fields = Dictionary(dictionary.map { ($0.key.lowercased().filter(\.isLetter), $0.value) },
                                uniquingKeysWith: { first, _ in first })
        for key in priorities {
            if let candidate = fields[key], let url = imageURL(in: candidate, depth: depth + 1) {
                return url
            }
        }
        return nil
    }

    func galleryItems(_ value: Any, depth: Int = 0) -> [URL] {
        guard depth <= 5 else { return [] }
        if let array = value as? [Any] {
            return array.compactMap { item in
                imageURL(in: item) ?? galleryItems(item, depth: depth + 1).first
            }
        }
        if let url = imageURL(in: value) { return [url] }
        guard let dictionary = value as? [String: Any] else { return [] }
        for key in ["list", "items", "data", "images", "screenshots"] {
            if let nested = dictionary.first(where: { $0.key.lowercased() == key })?.value {
                let found = galleryItems(nested, depth: depth + 1)
                if !found.isEmpty { return found }
            }
        }
        return []
    }

    func findGalleries(_ value: Any, depth: Int) {
        guard depth <= 6 else { return }
        if let dictionary = value as? [String: Any] {
            for key in dictionary.keys.sorted() {
                guard let child = dictionary[key] else { continue }
                let normalized = key.lowercased().filter(\.isLetter)
                if normalized.contains("screenshot") {
                    urls += galleryItems(child)
                } else {
                    findGalleries(child, depth: depth + 1)
                }
            }
        } else if let array = value as? [Any] {
            for child in array { findGalleries(child, depth: depth + 1) }
        }
    }

    findGalleries(root, depth: 0)
    return uniqueGameScreenshotURLs(urls)
}

private func uniqueGameScreenshotURLs(_ urls: [URL]) -> [URL] {
    var seen = Set<String>()
    return urls.filter { url in
        let key = (url.host?.lowercased() ?? "") + url.path.lowercased()
        return seen.insert(key).inserted
    }.prefix(8).map { $0 }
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

private func collectEmojis(_ any: Any, depth: Int, groupCode: String? = nil, into out: inout [String: String]) {
    if depth > 6 { return }
    if let d = any as? [String: Any] {
        let currentGroup = d.str("group_code").nonEmpty ?? groupCode
        var code: String?
        var url: String?
        for k in ["name", "code", "text", "emoji", "emoji_name", "title", "alias", "key", "desc"] {
            if let s = d[k] as? String, let c = emojiCode(s, groupCode: currentGroup) { code = c; break }
        }
        for k in ["url", "img", "image", "img_url", "image_url", "src", "icon", "pic", "static_url", "png", "thumb"] {
            if let s = d[k] as? String, s.hasPrefix("http") { url = s; break }
        }
        if let code, let url { out[code] = url }
        for v in d.values { collectEmojis(v, depth: depth + 1, groupCode: currentGroup, into: &out) }
    } else if let a = any as? [Any] {
        for v in a { collectEmojis(v, depth: depth + 1, groupCode: groupCode, into: &out) }
    }
}

/// 接口把分组前缀和短代码分开返回，合成帖子正文使用的完整标记。
private func emojiCode(_ s: String, groupCode: String? = nil) -> String? {
    let t = s.trimmingCharacters(in: CharacterSet(charactersIn: "[] \n"))
    let prefixes = ["cube_", "heygirl_", "grandemoji_", "bigemoji_"]
    if prefixes.contains(where: { t.hasPrefix($0) }) {
        return t.count <= 48 && !t.contains(" ") ? t : nil
    }
    let supportedGroups = ["cube", "heygirl", "grandemoji", "bigemoji"]
    guard let groupCode, supportedGroups.contains(groupCode), !t.isEmpty, t.count <= 40, !t.contains(" ") else { return nil }
    return "\(groupCode)_\(t)"
}

private func parseComment(_ c: [String: Any]) -> HeyComment {
    let user = c.dict("user")
    let userLevel = user?.dict("level_info")?.int("level")
        ?? user?.int("level")
        ?? c.dict("level_info")?.int("level")
        ?? c.int("level")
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
        imageURL: httpsURL(firstImg),
        userId: user?.str("userid").nonEmpty ?? user?.str("heybox_id").nonEmpty ?? user?.str("user_id").nonEmpty,
        userLevel: userLevel,
        createdAt: c.int("create_at") > 0 ? TimeInterval(c.int("create_at")) : nil,
        isCy: (c.int("is_cy") == 1 || c.dict("cy_info") != nil) ? true : nil   // 字段名为推测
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
