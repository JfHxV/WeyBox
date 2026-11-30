"""二维码编码器（tools/qr_ref.py，Swift 版 QRCode.swift 的参考实现）：用 OpenCV 解码验证。"""
import random
import string
import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent.parent / "tools"))

try:
    import cv2
    import numpy as np
except ImportError:  # 没装 OpenCV 就跳过
    cv2 = None

from qr_ref import data_codewords, encode, qr_matrix  # noqa: E402


def render(matrix, scale=8, quiet=4):
    n = len(matrix)
    img = np.full(((n + 2 * quiet) * scale,) * 2, 255, np.uint8)
    for y in range(n):
        for x in range(n):
            if matrix[y][x]:
                img[(y + quiet) * scale:(y + quiet + 1) * scale,
                    (x + quiet) * scale:(x + quiet + 1) * scale] = 0
    return img


@unittest.skipIf(cv2 is None, "需要 opencv-python-headless")
class QRTests(unittest.TestCase):
    def decode(self, text):
        out, _, _ = cv2.QRCodeDetector().detectAndDecode(render(qr_matrix(text)))
        return out

    def test_samples(self):
        for text in ["hi", "https://api.example.com/account/qr_login/?qr=" + "a1b2c3d4e5" * 4, "中文测试 ✓"]:
            with self.subTest(text=text[:20]):
                self.assertEqual(self.decode(text), text)

    def test_capacity_boundaries(self):
        rnd = random.Random(1)
        for ver in range(1, 13):
            n = (data_codewords(ver) * 8 - 4 - (8 if ver <= 9 else 16)) // 8
            text = "".join(rnd.choice(string.ascii_letters + string.digits) for _ in range(n))
            with self.subTest(version=ver):
                self.assertEqual(encode(text)[0], ver)
                self.assertEqual(self.decode(text), text)


if __name__ == "__main__":
    unittest.main()
