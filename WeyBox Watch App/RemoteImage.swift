import SwiftUI
import UIKit
import ImageIO

/// 图片下载、解码与缓存。相同地址的并发请求共用一次网络下载。
actor ImageLoader {
    static let shared = ImageLoader()
    private let cache = NSCache<NSString, UIImage>()
    private var frameDurations: [NSString: [TimeInterval]] = [:]
    private var pending: [NSString: Task<(UIImage?, String?, [TimeInterval]?), Never>] = [:]

    init() { cache.countLimit = 40 }

    func clear() {
        cache.removeAllObjects()
        frameDurations.removeAll()
    }

    func preload(_ url: URL, maxPixels: Int?, category: ImageCategory) async {
        _ = await load(url, maxPixels: maxPixels, animated: true, category: category)
    }

    /// 返回解码图片、失败原因和逐帧时长。maxPixels 是缩略图最大边长。
    func load(_ url: URL, maxPixels: Int?, animated: Bool, category: ImageCategory)
    async -> (UIImage?, String?, [TimeInterval]?) {
        guard url.scheme == "https" else { return (nil, "只允许 https 图片", nil) }
        let keyText = "\(maxPixels ?? 0)|\(animated)|\(url.absoluteString)"
        let key = keyText as NSString
        if let image = cache.object(forKey: key) { return (image, nil, frameDurations[key]) }

        if let data = await DiskImageCache.shared.data(for: keyText, in: category),
           let decoded = decode(data, animated: animated, maxPixels: maxPixels) {
            cache.setObject(decoded.image, forKey: key)
            frameDurations[key] = decoded.durations
            return (decoded.image, nil, decoded.durations)
        }

        if let task = pending[key] { return await task.value }
        let task = Task { await self.fetch(url, key: key, keyText: keyText,
                                           maxPixels: maxPixels, animated: animated, category: category) }
        pending[key] = task
        let result = await task.value
        pending[key] = nil
        return result
    }

    private func fetch(_ url: URL, key: NSString, keyText: String, maxPixels: Int?,
                       animated: Bool, category: ImageCategory)
    async -> (UIImage?, String?, [TimeInterval]?) {
        var lastError = "未知错误"
        for candidate in candidates(for: url, maxPixels: maxPixels, animated: animated) {
            do {
                let (data, response) = try await NetworkDiagnostics.data(from: candidate)
                if let http = response as? HTTPURLResponse, http.statusCode >= 400 {
                    lastError = "HTTP \(http.statusCode)"
                    continue
                }
                guard data.count <= 15_000_000 else {
                    lastError = "图片过大"
                    continue
                }
                if let decoded = decode(data, animated: animated, maxPixels: maxPixels) {
                    cache.setObject(decoded.image, forKey: key)
                    frameDurations[key] = decoded.durations
                    await DiskImageCache.shared.store(data, key: keyText, in: category)
                    return (decoded.image, nil, decoded.durations)
                }
                lastError = "无法解码（\(data.count) 字节）"
            } catch {
                if error is CancellationError || (error as? URLError)?.code == .cancelled {
                    return (nil, nil, nil)
                }
                lastError = NetworkDiagnostics.describe(error)
            }
        }
        return (nil, lastError, nil)
    }

    private func decode(_ data: Data, animated: Bool, maxPixels: Int?) -> (image: UIImage, durations: [TimeInterval]?)? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let count = CGImageSourceGetCount(source)
        if animated, count > 1 {
            var frames: [UIImage] = []
            var durations: [TimeInterval] = []
            let step = max(1, (count + 59) / 60)
            for index in stride(from: 0, to: count, by: step) {
                guard let cgImage = makeFrame(source, index: index, maxPixels: maxPixels ?? 900) else { continue }
                frames.append(UIImage(cgImage: cgImage))
                let end = min(index + step, count)
                let delay = (index..<end).reduce(0) { $0 + frameDelay(source, index: $1) }
                durations.append(delay)
            }
            if frames.count > 1 {
                let total = durations.reduce(0, +)
                return (UIImage.animatedImage(with: frames, duration: total) ?? frames[0], durations)
            }
        }
        guard let cgImage = makeFrame(source, index: 0, maxPixels: maxPixels) else { return nil }
        return (UIImage(cgImage: cgImage), nil)
    }

    private func makeFrame(_ source: CGImageSource, index: Int, maxPixels: Int?) -> CGImage? {
        guard let maxPixels else {
            return CGImageSourceCreateImageAtIndex(source, index, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: max(1, maxPixels),
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceCreateThumbnailWithTransform: true
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, index, options as CFDictionary)
    }

    private func frameDelay(_ source: CGImageSource, index: Int) -> TimeInterval {
        let props = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any]
        let gif = props?[kCGImagePropertyGIFDictionary] as? [CFString: Any]
        let raw = (gif?[kCGImagePropertyGIFUnclampedDelayTime] as? NSNumber)?.doubleValue
            ?? (gif?[kCGImagePropertyGIFDelayTime] as? NSNumber)?.doubleValue
            ?? 0.1
        return max(0.02, raw)
    }

    private func candidates(for url: URL, maxPixels: Int?, animated: Bool) -> [URL] {
        let absolute = url.absoluteString
        let base = absolute.firstIndex(of: "?").map { String(absolute[..<$0]) } ?? absolute
        let ext = (URL(string: base)?.pathExtension ?? "").lowercased()
        let isCDN = url.host?.contains("max-c.com") == true
        let looksWebP = ext == "webp" || absolute.contains("format/webp")

        func converted(_ format: String, thumb: Bool = true) -> URL? {
            guard isCDN else { return nil }
            var query = "?imageMogr2/auto-orient/ignore-error/1/format/\(format)"
            if thumb, let maxPixels { query += "/thumbnail/\(maxPixels)x\(maxPixels)%3E" }
            return URL(string: base + query)
        }

        var list: [URL] = []
        func add(_ value: URL?) { if let value, !list.contains(value) { list.append(value) } }
        if animated && looksWebP { add(converted("gif", thumb: false)) }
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
    var fill = false
    var maxPixels: Int? = nil
    var placeholder = true
    var animated = true
    var category: ImageCategory = .postImage
    var onError: (String?) -> Void = { _ in }

    @AppStorage("debugMode") private var debugMode = false
    @State private var image: UIImage?
    @State private var durations: [TimeInterval]?
    @State private var failed = false
    @State private var reason: String?

    private var taskKey: String { "\(url?.absoluteString ?? "")|\(animated)|\(maxPixels ?? 0)" }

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
        .task(id: taskKey) { await load() }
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
            AnimatedFrames(frames: frames, durations: durations ?? [], fill: fill)
        } else if fill {
            Image(uiImage: firstFrame(image)).resizable().scaledToFill()
        } else {
            Image(uiImage: firstFrame(image)).resizable().scaledToFit()
        }
    }

    private func firstFrame(_ image: UIImage) -> UIImage { image.images?.first ?? image }

    private func load() async {
        image = nil
        durations = nil
        failed = false
        reason = nil
        guard let url else { return }
        let (loaded, error, frameTimes) = await ImageLoader.shared.load(
            url, maxPixels: maxPixels, animated: animated, category: category
        )
        if Task.isCancelled { return }
        image = loaded
        durations = frameTimes
        failed = loaded == nil
        reason = error
        onError(error)
    }
}

/// 按 GIF 各帧实际时长播放，避免长短帧被均匀拉伸。
struct AnimatedFrames: View {
    let frames: [UIImage]
    let durations: [TimeInterval]
    let fill: Bool

    var body: some View {
        TimelineView(.animation(minimumInterval: 0.04)) { context in
            let frame = frames[frameIndex(at: context.date)]
            let image = Image(uiImage: frame).resizable()
            if fill { image.scaledToFill() } else { image.scaledToFit() }
        }
    }

    private func frameIndex(at date: Date) -> Int {
        guard frames.count > 1 else { return 0 }
        let frameTimes = (0..<frames.count).map { index in
            index < durations.count ? max(0.02, durations[index]) : 0.1
        }
        let total = frameTimes.reduce(0, +)
        var elapsed = date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: max(total, 0.02))
        for (index, delay) in frameTimes.enumerated() {
            if elapsed < delay { return index }
            elapsed -= delay
        }
        return frames.count - 1
    }
}
