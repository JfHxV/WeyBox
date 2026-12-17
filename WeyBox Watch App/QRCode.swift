import Foundation

/// 純 Swift QR 編碼器（byte 模式、糾錯等級 L、自動選版本與遮罩）。
/// watchOS 沒有 CoreImage，所以自己畫。逐行移植自 tools/qr_ref.py（已用 OpenCV 驗證 1–40 版）。
struct QRCode {
    let size: Int
    let modules: [[Bool]]

    init?(text: String) {
        guard let (ver, codewords) = QRCode.encode(Array(text.utf8)) else { return nil }
        size = ver * 4 + 17
        modules = QRCode.build(version: ver, codewords: codewords)
    }

    // MARK: - 表格（糾錯等級 L）

    private static let eccPerBlock = [-1, 7, 10, 15, 20, 26, 18, 20, 24, 30, 18, 20, 24, 26, 30, 22, 24, 28, 30, 28, 28, 28, 28, 30, 30, 26, 28, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30]
    private static let numBlocks   = [-1, 1, 1, 1, 1, 1, 2, 2, 2, 2, 4, 4, 4, 4, 4, 6, 6, 6, 6, 7, 8, 8, 9, 9, 10, 12, 12, 12, 13, 14, 15, 16, 17, 18, 19, 19, 20, 21, 22, 24, 25]

    private static func rawModules(_ ver: Int) -> Int {
        var r = (16 * ver + 128) * ver + 64
        if ver >= 2 {
            let n = ver / 7 + 2
            r -= (25 * n - 10) * n - 55
            if ver >= 7 { r -= 36 }
        }
        return r
    }

    private static func dataCodewords(_ ver: Int) -> Int {
        rawModules(ver) / 8 - eccPerBlock[ver] * numBlocks[ver]
    }

    // MARK: - Reed-Solomon

    private static func rsMul(_ x: Int, _ y: Int) -> Int {
        var z = 0
        for i in stride(from: 7, through: 0, by: -1) {
            z = (z << 1) ^ ((z >> 7) * 0x11D)
            z ^= ((y >> i) & 1) * x
        }
        return z
    }

    private static func rsDivisor(_ degree: Int) -> [Int] {
        var result = [Int](repeating: 0, count: degree - 1) + [1]
        var root = 1
        for _ in 0..<degree {
            for j in 0..<degree {
                result[j] = rsMul(result[j], root)
                if j + 1 < degree { result[j] ^= result[j + 1] }
            }
            root = rsMul(root, 0x02)
        }
        return result
    }

    private static func rsRemainder(_ data: [Int], _ divisor: [Int]) -> [Int] {
        var result = [Int](repeating: 0, count: divisor.count)
        for b in data {
            let factor = b ^ result.removeFirst()
            result.append(0)
            for i in 0..<divisor.count { result[i] ^= rsMul(divisor[i], factor) }
        }
        return result
    }

    // MARK: - 資料編碼

    private static func encode(_ data: [UInt8]) -> (Int, [Int])? {
        var ver = 1
        while true {
            let cc = ver <= 9 ? 8 : 16
            if 4 + cc + 8 * data.count <= dataCodewords(ver) * 8 { break }
            ver += 1
            if ver > 40 { return nil }
        }
        let ccbits = ver <= 9 ? 8 : 16

        var bits: [Int] = []
        func put(_ val: Int, _ n: Int) {
            for i in stride(from: n - 1, through: 0, by: -1) { bits.append((val >> i) & 1) }
        }
        put(0b0100, 4)
        put(data.count, ccbits)
        for b in data { put(Int(b), 8) }
        let cap = dataCodewords(ver) * 8
        put(0, min(4, cap - bits.count))
        put(0, (8 - bits.count % 8) % 8)
        var pad = 0xEC
        while bits.count < cap {
            put(pad, 8)
            pad ^= 0xEC ^ 0x11
        }

        var cw: [Int] = []
        for i in stride(from: 0, to: bits.count, by: 8) {
            var v = 0
            for j in 0..<8 { v = (v << 1) | bits[i + j] }
            cw.append(v)
        }

        // 分塊 + 糾錯 + 交錯
        let nb = numBlocks[ver], eccLen = eccPerBlock[ver]
        let raw = rawModules(ver) / 8
        let short = nb - raw % nb
        let shortLen = raw / nb
        let div = rsDivisor(eccLen)
        var blocks: [[Int]] = []
        var k = 0
        for i in 0..<nb {
            let dlen = shortLen - eccLen + (i < short ? 0 : 1)
            var d = Array(cw[k..<(k + dlen)])
            k += dlen
            let ecc = rsRemainder(d, div)
            if i < short { d.append(0) }
            blocks.append(d + ecc)
        }
        var result: [Int] = []
        for i in 0..<blocks[0].count {
            for (j, blk) in blocks.enumerated() where i != shortLen - eccLen || j >= short {
                result.append(blk[i])
            }
        }
        return (ver, result)
    }

    // MARK: - 繪製矩陣

    private static func maskInvert(_ mask: Int, _ x: Int, _ y: Int) -> Bool {
        switch mask {
        case 0: return (x + y) % 2 == 0
        case 1: return y % 2 == 0
        case 2: return x % 3 == 0
        case 3: return (x + y) % 3 == 0
        case 4: return (x / 3 + y / 2) % 2 == 0
        case 5: return x * y % 2 + x * y % 3 == 0
        case 6: return (x * y % 2 + x * y % 3) % 2 == 0
        default: return ((x + y) % 2 + x * y % 3) % 2 == 0
        }
    }

    private static func build(version ver: Int, codewords: [Int]) -> [[Bool]] {
        let size = ver * 4 + 17
        var mod = [[Bool]](repeating: [Bool](repeating: false, count: size), count: size)
        var fn = [[Bool]](repeating: [Bool](repeating: false, count: size), count: size)

        func setf(_ x: Int, _ y: Int, _ dark: Bool) {
            mod[y][x] = dark
            fn[y][x] = true
        }

        // 時序線
        for i in 0..<size {
            setf(6, i, i % 2 == 0)
            setf(i, 6, i % 2 == 0)
        }
        // 定位圖案
        func finder(_ cx: Int, _ cy: Int) {
            for dy in -4...4 {
                for dx in -4...4 {
                    let x = cx + dx, y = cy + dy
                    if x >= 0 && x < size && y >= 0 && y < size {
                        let d = max(abs(dx), abs(dy))
                        setf(x, y, d != 2 && d != 4)
                    }
                }
            }
        }
        finder(3, 3)
        finder(size - 4, 3)
        finder(3, size - 4)
        // 校正圖案
        if ver >= 2 {
            let n = ver / 7 + 2
            let step = ver == 32 ? 26 : (ver * 4 + n * 2 + 1) / (n * 2 - 2) * 2
            var pos = (0..<(n - 1)).map { size - 7 - $0 * step }
            pos.append(6)
            pos.reverse()
            for i in 0..<n {
                for j in 0..<n {
                    if (i == 0 && j == 0) || (i == 0 && j == n - 1) || (i == n - 1 && j == 0) { continue }
                    for dy in -2...2 {
                        for dx in -2...2 {
                            setf(pos[i] + dx, pos[j] + dy, max(abs(dx), abs(dy)) != 1)
                        }
                    }
                }
            }
        }
        // 格式資訊（糾錯等級 L = 1）
        func formatBits(_ mask: Int) {
            let data = (1 << 3) | mask
            var rem = data
            for _ in 0..<10 { rem = (rem << 1) ^ ((rem >> 9) * 0x537) }
            let bits = ((data << 10) | rem) ^ 0x5412
            func g(_ i: Int) -> Bool { (bits >> i) & 1 != 0 }
            for i in 0..<6 { setf(8, i, g(i)) }
            setf(8, 7, g(6))
            setf(8, 8, g(7))
            setf(7, 8, g(8))
            for i in 9..<15 { setf(14 - i, 8, g(i)) }
            for i in 0..<8 { setf(size - 1 - i, 8, g(i)) }
            for i in 8..<15 { setf(8, size - 15 + i, g(i)) }
            setf(8, size - 8, true)
        }
        formatBits(0)
        // 版本資訊
        if ver >= 7 {
            var rem = ver
            for _ in 0..<12 { rem = (rem << 1) ^ ((rem >> 11) * 0x1F25) }
            let bits = (ver << 12) | rem
            for i in 0..<18 {
                let b = (bits >> i) & 1 != 0
                let a = size - 11 + i % 3
                let c = i / 3
                setf(a, c, b)
                setf(c, a, b)
            }
        }
        // 資料（之字形）
        var idx = 0
        var right = size - 1
        while right >= 1 {
            if right == 6 { right = 5 }
            for vert in 0..<size {
                for j in 0..<2 {
                    let x = right - j
                    let upward = ((right + 1) & 2) == 0
                    let y = upward ? size - 1 - vert : vert
                    if !fn[y][x] && idx < codewords.count * 8 {
                        mod[y][x] = ((codewords[idx >> 3] >> (7 - (idx & 7))) & 1) != 0
                        idx += 1
                    }
                }
            }
            right -= 2
        }

        func apply(_ mask: Int) {
            for y in 0..<size {
                for x in 0..<size where !fn[y][x] && maskInvert(mask, x, y) {
                    mod[y][x].toggle()
                }
            }
        }

        let patA: [Bool] = [false, false, false, false, true, false, true, true, true, false, true]
        let patB: [Bool] = [true, false, true, true, true, false, true, false, false, false, false]

        func penalty() -> Int {
            var res = 0
            var lines: [[Bool]] = mod
            for x in 0..<size { lines.append((0..<size).map { mod[$0][x] }) }
            for line in lines {
                var run = 1
                for k in 1..<size {
                    if line[k] == line[k - 1] {
                        run += 1
                    } else {
                        if run >= 5 { res += 3 + (run - 5) }
                        run = 1
                    }
                }
                if run >= 5 { res += 3 + (run - 5) }
                for k in 0..<(size - 10) {
                    let w = Array(line[k..<(k + 11)])
                    if w == patA || w == patB { res += 40 }
                }
            }
            for y in 0..<(size - 1) {
                for x in 0..<(size - 1) {
                    let c = mod[y][x]
                    if c == mod[y][x + 1] && c == mod[y + 1][x] && c == mod[y + 1][x + 1] { res += 3 }
                }
            }
            var dark = 0
            for row in mod { for v in row where v { dark += 1 } }
            let total = size * size
            let k = (abs(dark * 20 - total * 10) + total - 1) / total - 1
            return res + k * 10
        }

        var best = 0
        var bestPenalty = Int.max
        for m in 0..<8 {
            apply(m)
            formatBits(m)
            let p = penalty()
            if p < bestPenalty {
                best = m
                bestPenalty = p
            }
            apply(m)
        }
        apply(best)
        formatBits(best)
        return mod
    }
}
