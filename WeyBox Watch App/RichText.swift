import SwiftUI
import UIKit

enum RichSegment {
    case text(String)
    case emoji(String)
}

enum RichTextParser {
    private static let regex = try! NSRegularExpression(pattern: "\\[([a-zA-Z0-9\\u4e00-\\u9fa5_!\\-]+)\\]")

    /// 把 "你好[cube_滑稽]" 拆成文字和表情片段；表情表里没有的 [xxx] 原样保留为文字
    static func parse(_ text: String) -> [RichSegment] {
        let ns = text as NSString
        var out: [RichSegment] = []
        var last = 0
        for m in regex.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            let key = ns.substring(with: m.range(at: 1))
            guard EmojiCatalog.urls[key] != nil else { continue }
            if m.range.location > last {
                out.append(.text(ns.substring(with: NSRange(location: last, length: m.range.location - last))))
            }
            out.append(.emoji(key))
            last = m.range.location + m.range.length
        }
        if last < ns.length { out.append(.text(ns.substring(from: last))) }
        return out
    }
}

/// 表情图片下载 + 内存缓存
actor EmojiStore {
    static let shared = EmojiStore()
    private var cache: [String: UIImage] = [:]

    func clear() { cache.removeAll() }

    func image(for key: String) async -> UIImage? {
        if let c = cache[key] { return c }
        guard let s = EmojiCatalog.url(for: key), let url = httpsURL(s),
              let (data, _) = try? await NetworkDiagnostics.data(from: url),
              data.count <= 500_000,
              let base = UIImage(data: data), let cg = base.cgImage else { return nil }
        // 通过调整 scale，让表情在文字里约 18pt 高
        let img = UIImage(cgImage: cg, scale: CGFloat(cg.height) / 18, orientation: .up)
        cache[key] = img
        return img
    }
}

/// 支持小黑盒表情的文字：表情图片会插在文字中间（Text + Image 拼接，能自动换行）
struct RichText: View {
    let text: String
    @State private var images: [String: UIImage] = [:]
    @State private var catalogRevision = 0

    init(_ text: String) { self.text = text }

    private var segments: [RichSegment] { RichTextParser.parse(text) }

    var body: some View {
        let _ = catalogRevision
        segments.reduce(Text("")) { (acc: Text, seg: RichSegment) -> Text in
            switch seg {
            case .text(let s):
                return acc + Text(s)
            case .emoji(let key):
                if let img = images[key] { return acc + Text(Image(uiImage: img)).baselineOffset(-3) }   // 往下偏移一点，和文字对齐
                return acc + Text("▫︎")
            }
        }
        .task(id: "\(text)#\(catalogRevision)") { await load() }
        .onReceive(NotificationCenter.default.publisher(for: .weyboxEmojiCatalogDidSync)) { _ in
            images.removeAll()
            catalogRevision += 1
        }
    }

    private func load() async {
        for case .emoji(let key) in segments where images[key] == nil {
            if let img = await EmojiStore.shared.image(for: key) { images[key] = img }
        }
    }
}
