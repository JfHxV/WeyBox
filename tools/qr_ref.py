"""QR 編碼參考實作（byte 模式、ECC L、自動選版本與遮罩）。QRCode.swift 是它的逐行移植。"""
ECC_PER_BLOCK = [-1, 7, 10, 15, 20, 26, 18, 20, 24, 30, 18, 20, 24, 26, 30, 22, 24, 28, 30, 28, 28, 28, 28, 30, 30, 26, 28, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30]
NUM_BLOCKS    = [-1, 1, 1, 1, 1, 1, 2, 2, 2, 2, 4, 4, 4, 4, 4, 6, 6, 6, 6, 7, 8, 8, 9, 9, 10, 12, 12, 12, 13, 14, 15, 16, 17, 18, 19, 19, 20, 21, 22, 24, 25]

def raw_modules(ver):
    r = (16 * ver + 128) * ver + 64
    if ver >= 2:
        n = ver // 7 + 2
        r -= (25 * n - 10) * n - 55
        if ver >= 7: r -= 36
    return r

def data_codewords(ver):
    return raw_modules(ver) // 8 - ECC_PER_BLOCK[ver] * NUM_BLOCKS[ver]

def rs_divisor(degree):
    result = [0] * (degree - 1) + [1]
    root = 1
    for _ in range(degree):
        for j in range(degree):
            result[j] = rs_mul(result[j], root)
            if j + 1 < degree: result[j] ^= result[j + 1]
        root = rs_mul(root, 0x02)
    return result

def rs_mul(x, y):
    z = 0
    for i in range(7, -1, -1):
        z = (z << 1) ^ ((z >> 7) * 0x11D)
        z ^= ((y >> i) & 1) * x
    return z

def rs_remainder(data, divisor):
    result = [0] * len(divisor)
    for b in data:
        factor = b ^ result.pop(0)
        result.append(0)
        for i, c in enumerate(divisor):
            result[i] ^= rs_mul(c, factor)
    return result

def encode(text):
    data = text.encode("utf-8")
    ver = 1
    while True:
        ccbits = 8 if ver <= 9 else 16
        if 4 + ccbits + 8 * len(data) <= data_codewords(ver) * 8: break
        ver += 1
        if ver > 40: raise ValueError("too long")
    bits = []
    def put(val, n):
        for i in range(n - 1, -1, -1): bits.append((val >> i) & 1)
    put(0b0100, 4); put(len(data), ccbits)
    for b in data: put(b, 8)
    cap = data_codewords(ver) * 8
    put(0, min(4, cap - len(bits)))
    put(0, (-len(bits)) % 8)
    pad = 0xEC
    while len(bits) < cap:
        put(pad, 8); pad ^= 0xEC ^ 0x11
    cw = [sum(bits[i + j] << (7 - j) for j in range(8)) for i in range(0, len(bits), 8)]

    # 分塊 + 糾錯 + 交錯
    nb, eccLen = NUM_BLOCKS[ver], ECC_PER_BLOCK[ver]
    raw = raw_modules(ver) // 8
    short = nb - raw % nb
    shortLen = raw // nb
    blocks, k, div = [], 0, rs_divisor(eccLen)
    for i in range(nb):
        dlen = shortLen - eccLen + (0 if i < short else 1)
        d = cw[k:k + dlen]; k += dlen
        ecc = rs_remainder(d, div)
        if i < short: d = d + [0]
        blocks.append(d + ecc)
    final = []
    for i in range(len(blocks[0])):
        for j, blk in enumerate(blocks):
            if i != shortLen - eccLen or j >= short:
                final.append(blk[i])
    return ver, final

def build(ver, codewords):
    size = ver * 4 + 17
    mod = [[False] * size for _ in range(size)]
    fn = [[False] * size for _ in range(size)]
    def setf(x, y, dark):
        mod[y][x] = dark; fn[y][x] = True
    for i in range(size):
        setf(6, i, i % 2 == 0); setf(i, 6, i % 2 == 0)
    def finder(cx, cy):
        for dy in range(-4, 5):
            for dx in range(-4, 5):
                x, y = cx + dx, cy + dy
                if 0 <= x < size and 0 <= y < size:
                    setf(x, y, max(abs(dx), abs(dy)) not in (2, 4))
    finder(3, 3); finder(size - 4, 3); finder(3, size - 4)
    if ver >= 2:
        n = ver // 7 + 2
        step = 26 if ver == 32 else (ver * 4 + n * 2 + 1) // (n * 2 - 2) * 2
        pos = list(reversed([size - 7 - i * step for i in range(n - 1)] + [6]))
        for i in range(n):
            for j in range(n):
                if (i == 0 and j == 0) or (i == 0 and j == n - 1) or (i == n - 1 and j == 0): continue
                for dy in range(-2, 3):
                    for dx in range(-2, 3):
                        setf(pos[i] + dx, pos[j] + dy, max(abs(dx), abs(dy)) != 1)
    def format_bits(mask):
        data = (1 << 3) | mask   # ECC L = 1
        rem = data
        for _ in range(10): rem = (rem << 1) ^ ((rem >> 9) * 0x537)
        bits = ((data << 10) | rem) ^ 0x5412
        g = lambda i: (bits >> i) & 1 != 0
        for i in range(0, 6): setf(8, i, g(i))
        setf(8, 7, g(6)); setf(8, 8, g(7)); setf(7, 8, g(8))
        for i in range(9, 15): setf(14 - i, 8, g(i))
        for i in range(0, 8): setf(size - 1 - i, 8, g(i))
        for i in range(8, 15): setf(8, size - 15 + i, g(i))
        setf(8, size - 8, True)
    format_bits(0)
    if ver >= 7:
        rem = ver
        for _ in range(12): rem = (rem << 1) ^ ((rem >> 11) * 0x1F25)
        bits = (ver << 12) | rem
        for i in range(18):
            b = (bits >> i) & 1 != 0
            a = size - 11 + i % 3; c = i // 3
            setf(a, c, b); setf(c, a, b)
    # 資料
    i = 0
    right = size - 1
    while right >= 1:
        if right == 6: right = 5
        for vert in range(size):
            for j in range(2):
                x = right - j
                upward = ((right + 1) & 2) == 0
                y = size - 1 - vert if upward else vert
                if not fn[y][x] and i < len(codewords) * 8:
                    mod[y][x] = (codewords[i >> 3] >> (7 - (i & 7))) & 1 != 0
                    i += 1
        right -= 2
    def apply(mask):
        for y in range(size):
            for x in range(size):
                inv = [(x + y) % 2 == 0, y % 2 == 0, x % 3 == 0, (x + y) % 3 == 0,
                       (x // 3 + y // 2) % 2 == 0, x * y % 2 + x * y % 3 == 0,
                       (x * y % 2 + x * y % 3) % 2 == 0, ((x + y) % 2 + x * y % 3) % 2 == 0][mask]
                if inv and not fn[y][x]: mod[y][x] = not mod[y][x]
    def penalty():
        res = 0
        lines = [[mod[y][x] for x in range(size)] for y in range(size)] + \
                [[mod[y][x] for y in range(size)] for x in range(size)]
        A = [False]*4 + [True, False, True, True, True, False, True]
        B = [True, False, True, True, True, False, True] + [False]*4
        for line in lines:
            run = 1
            for k in range(1, size):
                if line[k] == line[k - 1]: run += 1
                else:
                    if run >= 5: res += 3 + (run - 5)
                    run = 1
            if run >= 5: res += 3 + (run - 5)
            for k in range(size - 10):
                w = line[k:k + 11]
                if w == A or w == B: res += 40
        for y in range(size - 1):
            for x in range(size - 1):
                c = mod[y][x]
                if c == mod[y][x + 1] == mod[y + 1][x] == mod[y + 1][x + 1]: res += 3
        dark = sum(sum(1 for v in row if v) for row in mod)
        total = size * size
        k = (abs(dark * 20 - total * 10) + total - 1) // total - 1
        return res + k * 10
    best, bestp = 0, None
    for m in range(8):
        apply(m); format_bits(m)
        p = penalty()
        if bestp is None or p < bestp: best, bestp = m, p
        apply(m)
    apply(best); format_bits(best)
    return mod

def qr_matrix(text):
    ver, cw = encode(text)
    return build(ver, cw)

if __name__ == "__main__":
    import cv2, numpy as np, random, string
    def render(m, scale=6, quiet=4):
        n = len(m); img = np.full(((n + 2*quiet) * scale,) * 2, 255, np.uint8)
        for y in range(n):
            for x in range(n):
                if m[y][x]:
                    img[(y+quiet)*scale:(y+quiet+1)*scale, (x+quiet)*scale:(x+quiet+1)*scale] = 0
        return img
    det = cv2.QRCodeDetector()
    fails = []
    tests = ["hi", "https://api.xiaoheihe.cn/account/qr_login/?qr=" + "a1b2c3d4e5" * 4, "中文測試 ✓"]
    for t in tests:
        out, _, _ = det.detectAndDecode(render(qr_matrix(t)))
        print("OK " if out == t else "FAIL", repr(t[:40]), "ver", encode(t)[0])
        if out != t: fails.append(t)
    random.seed(1)
    for ver in range(1, 41):
        n = (data_codewords(ver) * 8 - 4 - (8 if ver <= 9 else 16)) // 8
        t = "".join(random.choice(string.ascii_letters + string.digits) for _ in range(n))
        assert encode(t)[0] == ver, (ver, encode(t)[0])
        out, _, _ = det.detectAndDecode(render(qr_matrix(t), scale=4))
        if out != t: fails.append(ver); print("FAIL ver", ver)
    print("全部通過" if not fails else f"失敗: {fails}")
