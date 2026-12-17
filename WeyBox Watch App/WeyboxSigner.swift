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

    private static func generate(url: String, timestamp: Int, nonce: String) -> String {
        let s1 = substitute(String(timestamp), with: Array(dict.dropLast(2)))
        let s2 = substitute(normalize(url), with: dict)
        let s3 = substitute(nonce, with: dict)
        let inputs = [s1, s2, s3]
        let maxLen = inputs.map(\.count).max() ?? 0
        var combined: [Character] = []
        for i in 0..<maxLen {
            for value in inputs where i < value.count { combined.append(value[i]) }
        }

        let md5Hex = md5(String(combined.prefix(20)))
        var codes = md5Hex.suffix(6).map { Int($0.asciiValue ?? 0) }
        guard codes.count >= 4 else { return "00" }
        codes = mix(codes)
        let suffix = String(format: "%02d", codes.reduce(0, +) % 100)
        let prefix = substitute(String(md5Hex.prefix(5)), with: Array(dict.dropLast(4)))
        return String(prefix) + suffix
    }

    private static func normalize(_ url: String) -> String {
        let pathOnly = url.components(separatedBy: "?").first ?? url
        let parts = pathOnly.split(separator: "/").map(String.init)
        return "/" + parts.joined(separator: "/") + "/"
    }

    private static func substitute(_ value: String, with mapping: [Character]) -> [Character] {
        value.utf16.map { mapping[Int($0) % mapping.count] }
    }

    private static func w(_ value: Int) -> Int { (value & 128) != 0 ? (255 & ((value << 1) ^ 27)) : (value << 1) }
    private static func v(_ value: Int) -> Int { w(value) ^ value }
    private static func d(_ value: Int) -> Int { v(w(value)) }
    private static func q(_ value: Int) -> Int { d(v(w(value))) }
    private static func y(_ value: Int) -> Int { q(value) ^ d(value) ^ v(value) }

    private static func mix(_ values: [Int]) -> [Int] {
        var result = values
        result[0] = y(values[0]) ^ q(values[1]) ^ d(values[2]) ^ v(values[3])
        result[1] = v(values[0]) ^ y(values[1]) ^ q(values[2]) ^ d(values[3])
        result[2] = d(values[0]) ^ v(values[1]) ^ y(values[2]) ^ q(values[3])
        result[3] = q(values[0]) ^ d(values[1]) ^ v(values[2]) ^ y(values[3])
        return result
    }

    static func md5(_ input: String) -> String {
        Insecure.MD5.hash(data: Data(input.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    static func selfTest() -> Bool {
        hkey(path: "/bbs/app/feeds", time: "1700000000", nonce: "0123456789ABCDEF0123456789ABCDEF") == "YT27P47"
        && hkey(path: "/bbs/app/link/tree?x=1", time: "1760000000", nonce: "FEDCBA9876543210FEDCBA9876543210") == "UZ27076"
    }
}
