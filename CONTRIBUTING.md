# 贡献指南

感谢愿意帮忙！

## 开发环境

macOS + Xcode 15+，按 [README](README.md#构建) 生成或手动建工程。工具与测试只需要 Python 3：

```bash
pip install -r requirements-dev.txt
python -m unittest discover -s tests -v
```

## 提 issue

- Bug：说明 watchOS 版本、设备 / 模拟器、复现步骤、界面上显示的错误文字（App 的报错会带上服务器返回的原因）。
- 接口相关：按 [docs/API.md](docs/API.md#怎么抓包补全接口) 抓请求，**先脱敏**。

## 提 PR

- 一个 PR 只做一件事；说明改了什么、怎么验证的（模拟器 / 真机）。
- Swift 5、SwiftUI、4 空格缩进；界面文字使用简体中文。
- 改了签名或二维码逻辑：同步更新 `tools/` 里的 Python 参考实现，并让 `tests/` 通过。
- 改了数据处理方式（存什么、发给谁）：同步更新 `PrivacyPolicyView.swift` 并重新生成 `PRIVACY.md`。
- 未验证的接口 / 字段请在代码和 `docs/API.md` 里标明「推测」。

## 绝对不要提交

- Cookie、令牌、`.har` 抓包文件、真实用户 ID 或他人的数据。
- 绕过验证码 / 人机验证、自动签到、批量刷量、规避风控的代码——这类 PR 会被直接关闭。
- 从官方 App 提取的原生库或密钥。

## 许可

提交即表示你同意以 [MIT](LICENSE) 许可你的贡献。
