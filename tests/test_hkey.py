"""hkey 参考实现的回归测试。

向量 1–2：Swift 版 WeyboxSigner.selfTest() 里用的同一组；
向量 3–8：来自浏览器里真实请求的 (_time, nonce, hkey)，用来确认算法与网页端一致。
"""
import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent.parent / "tools"))
from ref_hkey import hkey  # noqa: E402

VECTORS = [
    ("/bbs/app/feeds", "1700000000", "0123456789ABCDEF0123456789ABCDEF", "YT27P47"),
    ("/bbs/app/link/tree?x=1", "1760000000", "FEDCBA9876543210FEDCBA9876543210", "UZ27076"),
    ("/bbs/app/profile/award/link", "1792749564", "6A44498052F92AD3CBF14E576FCB6D18", "ZPP3Z27"),
    ("/bbs/app/link/favour", "1792749574", "051CAAE2CBE3C5FE2AE2FAAD71F95F31", "XDIPW60"),
    ("/bbs/app/link/favour", "1792749580", "A73D137261D231D7282BD1731DA34042", "Y3YY327"),
    ("/bbs/app/profile/fav/folders", "1792749572", "EF6C00F959F9AB98B06AF1353C7380F0", "D7S2Y31"),
    ("/bbs/app/link/tree", "1792749560", "58F0F3E285D55F7A1E53ED723CD9D8FB", "PZPZD28"),
    ("/bbs/app/comment/create", "1792747987", "E64D1636FF83DE0008A4096C254DD79D", "WTPII58"),
]


class HkeyTests(unittest.TestCase):
    def test_vectors(self):
        for path, time, nonce, expected in VECTORS:
            with self.subTest(path=path, time=time):
                self.assertEqual(hkey(path, time, nonce), expected)

    def test_query_string_is_ignored(self):
        a = hkey("/bbs/app/link/tree", "1792749560", "58F0F3E285D55F7A1E53ED723CD9D8FB")
        b = hkey("/bbs/app/link/tree?link_id=1&page=2", "1792749560", "58F0F3E285D55F7A1E53ED723CD9D8FB")
        self.assertEqual(a, b)


if __name__ == "__main__":
    unittest.main()
