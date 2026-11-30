import Foundation
import Combine

enum SearchQuery {
    /// 整理输入的关键词：
    /// 1. 去掉拼音输入法在音节之间留下的特殊空格（U+2006 等，看起来像空格，其实不是普通空格）；
    /// 2. 去掉汉字与汉字之间的空格（听写 / 拼音输入有时会这样分隔）；
    /// 3. 其余空白合并成一个并去掉首尾空白。英文单词之间的空格会保留。
    static func normalize(_ raw: String) -> String {
        var s = raw
        let separators = CharacterSet(charactersIn:
            "\u{2000}\u{2001}\u{2002}\u{2003}\u{2004}\u{2005}\u{2006}\u{2007}\u{2008}\u{2009}\u{200A}"
            + "\u{200B}\u{202F}\u{205F}\u{2060}\u{3000}\u{FEFF}")
        s = String(s.unicodeScalars.filter { !separators.contains($0) })
        s = s.replacingOccurrences(of: "\u{00A0}", with: " ")

        let han = "[\\u3400-\\u4DBF\\u4E00-\\u9FFF\\uF900-\\uFAFF]"
        s = s.replacingOccurrences(of: "(?<=\(han))\\s+(?=\(han))", with: "", options: .regularExpression)
        s = s.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
        return s.trimmed
    }
}

/// 最近一次搜索的关键词：第二页（游戏页）据此显示「相关游戏」。只放内存，重启后清空。
final class SearchContext: ObservableObject {
    static let shared = SearchContext()
    @Published var term = ""
    private init() {}
}
