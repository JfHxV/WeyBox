# WeyBox for Apple Watch

English · [简体中文](README.md)

An **unofficial** standalone Apple Watch client for Heybox (小黑盒), written in SwiftUI (watchOS 9+, no iPhone app required). The UI is in Simplified Chinese.


> ⚠️ Not affiliated with Heybox. It uses the **private web API** used by the Heybox website, which may violate their terms of service and may get your account restricted. The API can change at any time. Use at your own risk and keep request volume low.

## Features

- Five swipeable pages: search (page -1, with history and hot searches) · feed · games (related games for the last search) · messages · profile; post detail is two pages (content + sections / like / favourite / comments) (short posts / articles), fullscreen image viewer (tap, Digital Crown zoom, pan)
- Comments: paging, full replies per floor, inline Heybox emoji (cube / heygirl, all listed in `EmojiMap.swift`)
- Interactions: like / unlike posts and comments, favourite / unfavourite, comment and reply (¹)
- Account: QR-code login (scan the code on the watch with the Heybox phone app), profile (avatar, followers, following, likes received)
- Settings: no-image mode, image previews, privacy policy, clear cache / wipe local data, log out
- Security: credentials in Keychain, cookie only sent to the official API host, input size limits, comment rate limit — see [SECURITY.md](SECURITY.md)

¹ Posting comments needs the website's `_rnd` signature, which is **not implemented** (the server answers "missing parameters"). See [docs/API.md](docs/API.md).

Not implemented: phone-number login, daily check-in (app-only endpoint with native signing), video playback, image upload.

## Build

Requires macOS, Xcode 15+, and a watchOS 9.0+ simulator or device.

```bash
brew install xcodegen
xcodegen generate
open WeyBox.xcodeproj
```

`project.yml` has not been fully verified by the author; if generation fails, create a watch-only app target manually and add everything under `Sources/WeyBox/` plus `Resources/PrivacyInfo.xcprivacy` (see the Chinese README, option B).

## Tests

```bash
pip install -r requirements-dev.txt
python -m unittest discover -s tests -v
```

The hkey signer and the QR encoder have Python reference implementations (`tools/`) that the Swift code is ported from; the tests include signature vectors captured from real browser requests and decode generated QR codes with OpenCV.

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md). Please **redact captured traffic** (no cookies, tokens or user IDs). PRs that bypass CAPTCHAs / human verification, automate check-ins, or evade risk controls will not be accepted.

## License

[MIT](LICENSE). "Heybox" / "小黑盒" and related marks belong to their owners; this project is independent and not endorsed by them.
