"""hkey 签名的 Python 参考实现（WeyboxSigner.swift 是它的逐行移植）。

用法：python3 tools/ref_hkey.py /bbs/app/feeds <_time> <nonce>
"""
import hashlib
import sys

DICT = "AB45STUVWZEFGJ6CH01D237IXYPQRKLMN89"


def md5(s):
    return hashlib.md5(s.encode()).hexdigest()


def om(s, m):
    return "".join(m[ord(c) % len(m)] for c in s)


def norm(url):
    p = url.split("?")[0]
    return "/" + "/".join(x for x in p.split("/") if x) + "/"


def Wv(e):
    return (255 & ((e << 1) ^ 27)) if (128 & e) else (e << 1)


def Vv(e):
    return Wv(e) ^ e


def D(e):
    return Vv(Wv(e))


def qv(e):
    return D(Vv(Wv(e)))


def Yv(e):
    return qv(e) ^ D(e) ^ Vv(e)


def Gv(a):
    r = list(a)
    r[0] = Yv(a[0]) ^ qv(a[1]) ^ D(a[2]) ^ Vv(a[3])
    r[1] = Vv(a[0]) ^ Yv(a[1]) ^ qv(a[2]) ^ D(a[3])
    r[2] = D(a[0]) ^ Vv(a[1]) ^ Yv(a[2]) ^ qv(a[3])
    r[3] = qv(a[0]) ^ D(a[1]) ^ Vv(a[2]) ^ Yv(a[3])
    return r


def hkey(path, time, nonce):
    ts = int(time) + 1
    s1, s2, s3 = om(str(ts), DICT[:-2]), om(norm(path), DICT), om(nonce, DICT)
    ins, comb = [s1, s2, s3], []
    for i in range(max(len(x) for x in ins)):
        for s in ins:
            if i < len(s):
                comb.append(s[i])
    h = md5("".join(comb)[:20])
    codes = [ord(c) for c in h[-6:]]
    suffix = "%02d" % (sum(Gv(codes)) % 100)
    return om(h[:5], DICT[:-4]) + suffix


if __name__ == "__main__":
    if len(sys.argv) == 4:
        print(hkey(sys.argv[1], sys.argv[2], sys.argv[3]))
    else:
        print(hkey("/bbs/app/feeds", "1700000000", "0123456789ABCDEF0123456789ABCDEF"))
