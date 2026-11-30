import Foundation

/// 网页端的「写接口」（发评论等）要在 URL 里带 `_rnd=15:<64 位十六进制>`，
/// 这个算法不在本项目里。拿到算法后把实现写在这里并返回完整字符串；返回 nil 表示不带 `_rnd`。
enum RndSigner {
    static func rnd(path: String, time: String, nonce: String) -> String? {
        return nil
    }
}
