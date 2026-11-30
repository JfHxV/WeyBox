import SwiftUI
import UIKit

/// 自己下载 + 解码图片：比 AsyncImage 多了失败原因、WebP 转码、缩略图、动图。
/// 手表解不了 WebP；小黑盒的图床支持 imageMogr2 转码 / 缩略（网页端自己就在用），所以这里直接向图床要手表能解的格式和尺寸。
actor ImageLoader {
    static let shared = ImageLoader()
    private let cache = NSCache<NSString, UIImage>()

    init() { cache.countLimit = 40 }          // 手表内存小，限制缓存数量

    func clear() { cache.removeAllObjects() }

    /// 预先把图片取回来存进本地缓存（预获取用），不关心结果
    func preload(_ url: URL, maxPixels: Int?, category: ImageCategory) async {
        _ = await load(url, maxPixels: maxPixels, animated: false, category: category)
    }

    /// 返回 (图片, 失败原因)。maxPixels：列表 / 详情里要的最大边长（nil = 原图）；animated：希望保留动图。
    /// 先查内存，再查磁盘缓存，最后才联网；联网成功的图片会存到本地（按 category 分类，方便按优先顺序清除）。
    func load(_ url: URL, maxPixels: Int?, animated: Bool, category: ImageCategory) async -> (UIImage?, String?) {
        guard url.scheme == "https" else { return (nil, "只允许 https 图片") }
        let keyText = "\(maxPixels ?? 0)|\(animated)|\(url.absoluteString)"
        let key = keyText as NSString
        if let c = cache.object(forKey: key) { return (c, nil) }
        if let data = await DiskImageCache.shared.data(for: keyText, in: category), let img = UIImage(data: data) {
            cache.setObject(img, forKey: key)
            return (img, nil)
        }

        var lastError = "未知错误"
        for candidate in candidates(for: url, maxPixels: maxPixels, animated: animated) {
            do {
                let (data, resp) = try await NetworkDiagnostics.data(from: candidate)
                if let http = resp as? HTTPURLResponse, http.statusCode >= 400 {
                    lastError = "HTTP \(http.statusCode)"
                    continue
                }
                if data.count > 5_000_000 {            // 过大的响应直接丢弃，避免撑爆内存
                    lastError = "图片过大"
                    continue
                }
                if let img = UIImage(data: data) {
                    cache.setObject(img, forKey: key)
                    await DiskImageCache.shared.store(data, key: keyText, in: category)
                    return (img, nil)
                }
                lastError = "无法解码（\(data.count) 字节）"
            } catch {
                if error is CancellationError || (error as? URLError)?.code == .cancelled { return (nil, nil) }
                lastError = NetworkDiagnostics.describe(error)
            }
        }
        return (nil, lastError)
    }

    private func candidates(for url: URL, maxPixels: Int?, animated: Bool) -> [URL] {
        let s = url.absoluteString
        let base = s.firstIndex(of: "?").map { String(s[..<$0]) } ?? s
        let ext = (URL(string: base)?.pathExtension ?? "").lowercased()
        let isCDN = url.host?.contains("max-c.com") == true
        let looksWebP = ext == "webp" || s.contains("format/webp")

        func converted(_ format: String, thumb: Bool = true) -> URL? {
            guard isCDN else { return nil }
            var q = "?imageMogr2/auto-orient/ignore-error/1/format/\(format)"
            if thumb, let m = maxPixels { q += "/thumbnail/\(m)x\(m)%3E" }
            return URL(string: base + q)
        }

        var list: [URL] = []
        func add(_ u: URL?) { if let u, !list.contains(u) { list.append(u) } }

        if animated && looksWebP { add(converted("gif", thumb: false)) }      // 动图 WebP → GIF，手表才能播放
        // 需要缩小（列表 / 详情）或者格式是 WebP：直接向图床要缩略图 / 转码后的图
        if maxPixels != nil || looksWebP {
            add(converted((ext == "jpg" || ext == "jpeg") ? "jpg" : "png"))
        }
        add(url)
        add(converted("png"))
        return list
    }
}

struct RemoteImage: View {
    let url: URL?
    var fill = false              // true：填满裁切；false：完整显示
    var maxPixels: Int? = nil     // 列表 / 详情里图片的最大边长（nil = 原图）
    var placeholder = true        // false：加载中 / 失败时什么都不画
    var animated = false          // true：GIF 等动图会播放（否则只显示第一帧）
    var category: ImageCategory = .postImage      // 本地缓存的分类
    var onError: (String?) -> Void = { _ in }

    @AppStorage("debugMode") private var debugMode = false
    @State private var image: UIImage?
    @State private var failed = false
    @State private var reason: String?

    var body: some View {
        ZStack {
            if let image {
                picture(image)
            } else if placeholder {
                if failed { failureView } else { loadingView }
            } else {
                Color.clear
            }
        }
        .task(id: url) { await load() }
    }

    private var loadingView: some View {
        Color.gray.opacity(0.2).frame(minHeight: fill ? 0 : 80)
    }

    private var failureView: some View {
        VStack(spacing: 2) {
            Image(systemName: "photo").foregroundStyle(.secondary)
            if debugMode, let reason {
                Text(reason).font(.system(size: 9)).foregroundStyle(.red).lineLimit(3)
            }
        }
        .frame(maxWidth: .infinity, minHeight: fill ? 0 : 60)
    }

    @ViewBuilder
    private func picture(_ image: UIImage) -> some View {
        if animated, let frames = image.images, frames.count > 1 {
            AnimatedFrames(frames: frames, duration: image.duration, fill: fill)
        } else if fill {
            Image(uiImage: firstFrame(image)).resizable().scaledToFill()
        } else {
            Image(uiImage: firstFrame(image)).resizable().scaledToFit()
        }
    }

    private func firstFrame(_ image: UIImage) -> UIImage { image.images?.first ?? image }

    private func load() async {
        image = nil
        failed = false
        reason = nil
        guard let url else { return }
        let (img, err) = await ImageLoader.shared.load(url, maxPixels: maxPixels, animated: animated, category: category)
        if Task.isCancelled { return }
        image = img
        failed = (img == nil)
        reason = err
        onError(err)
    }
}

/// 逐帧播放 GIF（SwiftUI 的 Image 只会显示动图的第一帧）
struct AnimatedFrames: View {
    let frames: [UIImage]
    let duration: TimeInterval
    let fill: Bool

    var body: some View {
        TimelineView(.animation(minimumInterval: 0.05)) { context in
            let image = Image(uiImage: frame(at: context.date)).resizable()
            if fill { image.scaledToFill() } else { image.scaledToFit() }
        }
    }

    private func frame(at date: Date) -> UIImage {
        let total = max(duration, 0.1)
        let t = date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: total)
        let index = min(frames.count - 1, Int(t / total * Double(frames.count)))
        return frames[max(0, index)]
    }
}
