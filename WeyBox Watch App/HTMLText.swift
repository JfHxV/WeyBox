import Foundation

/// watchOS 没有 Jsoup / NSAttributedString(html:)，这里用正则做轻量解析。
enum HTMLText {

    static func plain(_ html: String) -> String {
        var s = String(html.prefix(200_000))          // 限长，避免恶意超长输入拖慢正则
        s = s.replacingOccurrences(of: "<br\\s*/?>", with: "\n", options: [.regularExpression, .caseInsensitive])
        s = s.replacingOccurrences(of: "</(?:p|div|li|h[1-6]|blockquote|tr)>", with: "\n", options: [.regularExpression, .caseInsensitive])
        s = s.replacingOccurrences(of: "<li\\b[^>]*>", with: "• ", options: [.regularExpression, .caseInsensitive])
        s = s.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
        return decodeEntities(s).trimmed
    }

    /// 帖子 HTML → 区块（段落 / 图片 / 引用 / 标题 / 列表）。
    /// 图片先整体换成占位符再解析，所以无论 <img> 出现在哪里（<p> / <div> / <a> / <figure> 里，或者直接裸露）都不会丢；
    /// 懒加载的图片（data-original / data-src）优先于 src。
    static func blocks(from rawHTML: String) -> [ContentBlock] {
        var html = String(rawHTML.prefix(400_000)).replacingOccurrences(of: "\u{FFFC}", with: "")
        var images: [URL] = []
        html = replaceImages(in: html, collecting: &images)
        // 容器标签统一当作段落
        html = html.replacingOccurrences(of: "<(/?)(?:div|section|figure|figcaption|article|center)\\b[^>]*>",
                                         with: "<$1p>", options: [.regularExpression, .caseInsensitive])

        guard let re = try? NSRegularExpression(
            pattern: "<(p|h[1-6]|blockquote|ul|ol)\\b[^>]*>(.*?)</\\1>",
            options: [.dotMatchesLineSeparators, .caseInsensitive]
        ) else { return [] }

        let ns = html as NSString
        var out: [ContentBlock] = []

        /// 把一段文字按图片占位符切开：文字 / 图片 交替输出
        func emit(_ raw: String, _ make: (String) -> ContentBlock.Kind) {
            let parts = raw.components(separatedBy: "\u{FFFC}")
            for (i, part) in parts.enumerated() {
                if i % 2 == 1 {
                    if let n = Int(part), n >= 0, n < images.count {
                        out.append(ContentBlock(.image(images[n], isVideo: false)))
                    }
                } else {
                    let t = part.trimmed
                    if !t.isEmpty { out.append(ContentBlock(make(t))) }
                }
            }
        }

        var last = 0
        for m in re.matches(in: html, range: NSRange(location: 0, length: ns.length)) {
            if m.range.location > last {            // 块与块之间游离的文字 / 图片
                emit(plain(ns.substring(with: NSRange(location: last, length: m.range.location - last))), { .text($0) })
            }
            last = m.range.location + m.range.length

            let tag = ns.substring(with: m.range(at: 1)).lowercased()
            let inner = ns.substring(with: m.range(at: 2))
            switch tag {
            case "p":
                emit(plain(inner), { .text($0) })
            case "h4":
                emit(plain(inner), { .text("📌 " + $0) })
            case "blockquote":
                emit(plain(inner), { .quote($0) })
            case "ul", "ol":
                for item in matches("<li\\b[^>]*>(.*?)</li>", in: inner) {
                    emit(plain(item), { .text("• " + $0) })
                }
            default: // h1-h3, h5, h6
                emit(plain(inner), { .heading($0) })
            }
        }
        if last < ns.length {
            emit(plain(ns.substring(from: last)), { .text($0) })
        }
        return out
    }

    // MARK: - 图片

    /// 把所有 <img> 换成 "\u{FFFC}序号\u{FFFC}"，并把图片地址按序号收集起来
    private static func replaceImages(in html: String, collecting images: inout [URL]) -> String {
        guard let re = try? NSRegularExpression(pattern: "<img\\b[^>]*>", options: .caseInsensitive) else { return html }
        let ns = html as NSString
        var result = ""
        var last = 0
        for m in re.matches(in: html, range: NSRange(location: 0, length: ns.length)) {
            result += ns.substring(with: NSRange(location: last, length: m.range.location - last))
            last = m.range.location + m.range.length
            let tag = ns.substring(with: m.range)
            if tag.lowercased().contains("emoji") {
                result += attribute("alt", in: tag) ?? ""            // 行内表情图：用 alt 文字代替
            } else if let url = imageURL(in: tag) {
                result += "\u{FFFC}\(images.count)\u{FFFC}"
                images.append(url)
            }
        }
        result += ns.substring(from: last)
        return result
    }

    private static func imageURL(in tag: String) -> URL? {
        for name in ["data-original", "data-src", "data-url", "src"] {
            guard var raw = attribute(name, in: tag)?.trimmed, !raw.isEmpty else { continue }
            if raw.hasPrefix("//") { raw = "https:" + raw }
            if let u = httpsURL(raw) { return u }
        }
        return nil
    }

    private static func attribute(_ name: String, in tag: String) -> String? {
        matches("(?<![\\w-])\(name)\\s*=\\s*[\"']([^\"']*)[\"']", in: tag).first
    }

    /// 回传第 1 个擷取组的所有匹配
    private static func matches(_ pattern: String, in text: String) -> [String] {
        guard let re = try? NSRegularExpression(pattern: pattern, options: [.dotMatchesLineSeparators, .caseInsensitive]) else { return [] }
        let ns = text as NSString
        return re.matches(in: text, range: NSRange(location: 0, length: ns.length)).compactMap {
            $0.numberOfRanges > 1 ? ns.substring(with: $0.range(at: 1)) : nil
        }
    }

    // MARK: - 实体解码

    static func decodeEntities(_ s: String) -> String {
        var out = s
        let named = ["&nbsp;": " ", "&lt;": "<", "&gt;": ">", "&quot;": "\"", "&apos;": "'"]
        for (k, v) in named { out = out.replacingOccurrences(of: k, with: v) }

        if let re = try? NSRegularExpression(pattern: "&#(x?)([0-9a-fA-F]+);") {
            let ns = out as NSString
            var result = out
            for m in re.matches(in: out, range: NSRange(location: 0, length: ns.length)).reversed() {
                let isHex = ns.substring(with: m.range(at: 1)) == "x"
                let digits = ns.substring(with: m.range(at: 2))
                if let code = UInt32(digits, radix: isHex ? 16 : 10),
                   let scalar = Unicode.Scalar(code),
                   let r = Range(m.range, in: result) {
                    result.replaceSubrange(r, with: String(Character(scalar)))
                }
            }
            out = result
        }
        return out.replacingOccurrences(of: "&amp;", with: "&")
    }
}

/// 只接受 https（http 会升级成 https）；拒绝 file: / javascript: 等其他协议
func httpsURL(_ s: String?) -> URL? {
    guard var text = s?.trimmingCharacters(in: .whitespacesAndNewlines),
          !text.isEmpty, text.count <= 2048 else { return nil }
    if text.hasPrefix("http://") { text = "https://" + String(text.dropFirst(7)) }
    guard let url = URL(string: text), url.scheme == "https", url.host != nil else { return nil }
    return url
}

extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}
