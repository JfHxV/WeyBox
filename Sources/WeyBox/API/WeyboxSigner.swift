import Foundation
import CryptoKit

/// 小黑盒请求签名 hkey（与 `_time`、`nonce` 一起放在查询参数里）。
/// 只与「路径 + 时间 + nonce」有关；Python 参考实现见 tools/ref_hkey.py，tests/test_hkey.py 用真实抓包向量验证。
enum WeyboxSigner {
    private static let dict = Array("AB45STUVWZEFGJ6CH01D237IXYPQRKLMN89")

    static func time() -> String { String(Int(Date().timeIntervalSince1970)) }

    static func nonce(time: String) -> String {
        md5(time + String(Double.random(in: 0..<1))).uppercased()
    }

    /// path 只取 "?" 之前的部分参与签名；时间戳 +1
    static func hkey(path: String, time: String, nonce: String) -> String {
        generate(url: path, timestamp: (Int(time) ?? 0) + 1, nonce: nonce)
    }

    // MARK: - 核心

    private static func generate(url: String, timestamp: Int, nonce: String) -> String {
        let s1 = substitute(String(timestamp), with: Array(dict.dropLast(2)))
        let s2 = substitute(normalize(url), with: dict)
        let s3 = substitute(nonce, with: dict)

        // 三个字符串交错拼接，取前 20 个字符
        let inputs = [s1, s2, s3]
        let maxLen = inputs.map(\.count).max() ?? 0
        var combined: [Character] = []
        for i in 0..<maxLen {
            for s in inputs where i < s.count { combined.append(s[i]) }
        }

        let md5Hex = md5(String(combined.prefix(20)))
        var codes = md5Hex.suffix(6).map { Int($0.asciiValue ?? 0) }
        guard codes.count >= 4 else { return "00" }

        codes = mix(codes)
        // 6 个数字全部加总（后两个保持原值）
        let suffix = String(format: "%02d", codes.reduce(0, +) % 100)
        let prefix = substitute(String(md5Hex.prefix(5)), with: Array(dict.dropLast(4)))
        return String(prefix) + suffix
    }

    private static func normalize(_ url: String) -> String {
        let pathOnly = url.components(separatedBy: "?").first ?? url
        let parts = pathOnly.split(separator: "/").map(String.init)
        return "/" + parts.joined(separator: "/") + "/"
    }

    private static func substitute(_ s: String, with m: [Character]) -> [Character] {
        s.utf16.map { m[Int($0) % m.count] }
    }

    // MARK: - GF(2^8) 混合

    private static func wv(_ e: Int) -> Int { (e & 128) != 0 ? (255 & ((e << 1) ^ 27)) : (e << 1) }
    private static func vv(_ e: Int) -> Int { wv(e) ^ e }
    private static func dv(_ e: Int) -> Int { vv(wv(e)) }
    private static func qv(_ e: Int) -> Int { dv(vv(wv(e))) }
    private static func yv(_ e: Int) -> Int { qv(e) ^ dv(e) ^ vv(e) }

    private static func mix(_ a: [Int]) -> [Int] {
        var r = a
        r[0] = yv(a[0]) ^ qv(a[1]) ^ dv(a[2]) ^ vv(a[3])
        r[1] = vv(a[0]) ^ yv(a[1]) ^ qv(a[2]) ^ dv(a[3])
        r[2] = dv(a[0]) ^ vv(a[1]) ^ yv(a[2]) ^ qv(a[3])
        r[3] = qv(a[0]) ^ dv(a[1]) ^ vv(a[2]) ^ yv(a[3])
        return r
    }

    static func md5(_ input: String) -> String {
        Insecure.MD5.hash(data: Data(input.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    // MARK: - 自检（测试向量由 tools/ref_hkey.py 算出）

    static func selfTest() -> Bool {
        hkey(path: "/bbs/app/feeds", time: "1700000000", nonce: "0123456789ABCDEF0123456789ABCDEF") == "YT27P47"
        && hkey(path: "/bbs/app/link/tree?x=1", time: "1760000000", nonce: "FEDCBA9876543210FEDCBA9876543210") == "UZ27076"
    }
}
