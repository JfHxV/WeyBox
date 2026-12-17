import Foundation

enum GamePlatforms {
    private static let platformFields = [
        "platforminfos", "platforminfo", "platformsinfo", "platformslist", "supportedplatforms", "supportplatforms",
        "gameplatforms", "platforms", "platform", "platformlist",
        "platformsurl", "platformurl", "platformsicon", "platformicon", "platformiconlist",
        "platformtypes", "platformnames", "platformsupport", "platformsupportinfo",
        "supportedplatformlist", "supportplatformlist", "storeplatforms"
    ]
    private static let storeHosts: [(String, String)] = [
        ("steampowered.com", "Steam"), ("playstation.com", "PlayStation"),
        ("xbox.com", "Xbox"), ("epicgames.com", "Epic Games"),
        ("rockstargames.com", "Rockstar Games"),
        ("nintendo.com", "Nintendo Switch"), ("nintendo.co.jp", "Nintendo Switch"),
        ("gog.com", "GOG"), ("wegame.com.cn", "WeGame"), ("battle.net", "Battle.net")
    ]

    static func parse(_ sources: [[String: Any]]) -> [String] {
        merge(sources.flatMap { platforms(in: $0, depth: 0) })
    }

    static func merge(_ sources: [String]...) -> [String] {
        var seen = Set<String>()
        return sources.joined().filter { seen.insert($0.lowercased()).inserted }
    }

    private static func platforms(in game: [String: Any], depth: Int) -> [String] {
        let fields = normalizedFields(game)
        var platforms = platformFields.compactMap { fields[$0] }.flatMap { values($0) }
        platforms += keyedPlatforms(fields, requireSupportFlag: true)

        let gameType = (fields["gametype"] as? String)?.trimmed.lowercased()
        if let gameType, let platform = knownName(gameType), platform != "PC" {
            platforms.append(platform)
        }
        // PC 目录也有其他商店。只在有 Steam 专属字段或 Steam 商店资源时补充 Steam。
        let steamPrice = fields["steampriceinfo"] as? [String: Any]
        let hasSteamPrice = ["steamprice", "steamcurrentprice"].compactMap { fields[$0] }.contains { isPrice($0) }
        let steamAppID = (fields["steamappid"] as? String) ?? (fields["steamappid"] as? NSNumber)?.stringValue ?? ""
        let hasSteamAppID = (UInt64(steamAppID) ?? 0) > 0
        let hasPriceData = (fields["price"] as? [String: Any])?.isEmpty == false
        let hasSteamListing = platforms.isEmpty && gameType == "pc" && hasSteamAppID && hasPriceData
        let steamArtwork = ["image", "cover", "headerimage", "librarybackground", "libarybackground"]
            .compactMap { fields[$0] as? String }
            .contains { raw in
                guard let url = platformURL(raw), let host = url.host?.lowercased() else { return false }
                return matches(host, domain: "steamstatic.com") && url.path.contains("/steam/apps/")
            }
        if steamPrice?.isEmpty == false || hasSteamPrice || hasSteamListing || steamArtwork {
            platforms.append("Steam")
        }

        // API responses sometimes put platform data under base_infos / result or a
        // game-specific wrapper whose key changes between app versions. Walk nested
        // objects as well as the known containers; only recognized platform fields
        // and explicit support flags contribute platform names.
        if depth < 6 {
            for (key, value) in fields where !platformFields.contains(key) {
                if let nested = value as? [String: Any] {
                    platforms += self.platforms(in: nested, depth: depth + 1)
                } else if let list = value as? [Any] {
                    for item in list {
                        if let nested = item as? [String: Any] {
                            platforms += self.platforms(in: nested, depth: depth + 1)
                        }
                    }
                }
            }
        }
        return platforms
    }

    private static func values(_ raw: Any, depth: Int = 0) -> [String] {
        guard depth < 5 else { return [] }
        if let text = raw as? String {
            return text.components(separatedBy: CharacterSet(charactersIn: "、,，;；|\n"))
                .flatMap { part -> [String] in
                    let value = HTMLText.plain(part)
                    guard !isPlaceholder(value) else { return [] }
                    if platformURL(value) != nil || value.hasPrefix("/") { return label(value).map { [$0] } ?? [] }
                    return value.components(separatedBy: "/").compactMap { label($0) }
                }
        }
        if let list = raw as? [Any] {
            return list.flatMap { values($0, depth: depth + 1) }
        }
        guard let dictionary = raw as? [String: Any] else { return [] }
        let fields = normalizedFields(dictionary)
        if hasDisabledFlag(fields) { return [] }

        // 官网的 platform_infos 使用 key（例如 ps4）。商店链接可以识别只有图标的条目。
        let identifiers = ["key", "code", "platf", "platformname", "platform", "name", "displayname", "title", "text", "value"]
        let links = ["url", "link", "storeurl", "platformurl", "icon", "platformicon", "img", "image", "logo", "pic", "thumb"]
        let descriptions = identifiers.compactMap { fields[$0] as? String }
        let addresses = links.compactMap { fields[$0] as? String }
        if let platform = (descriptions + addresses).lazy.compactMap({ identifiedPlatform($0) }).first {
            return [platform]
        }
        if let name = descriptions.lazy.compactMap({ label($0) }).first { return [name] }

        let nestedKeys = platformFields + ["list", "items", "data"]
        let nested = nestedKeys.compactMap { fields[$0] }.flatMap { values($0, depth: depth + 1) }
        return keyedPlatforms(fields, requireSupportFlag: false) + nested
    }

    private static func keyedPlatforms(_ fields: [String: Any], requireSupportFlag: Bool) -> [String] {
        fields.keys.sorted().compactMap { key in
            guard let value = fields[key], !isDisabled(value) else { return nil }
            if let details = value as? [String: Any], hasDisabledFlag(normalizedFields(details)) { return nil }
            for prefix in ["supports", "support"] where key.hasPrefix(prefix) {
                if let platform = knownName(String(key.dropFirst(prefix.count))) { return platform }
            }
            if key.hasSuffix("supported") {
                return knownName(String(key.dropLast("supported".count)))
            }
            return requireSupportFlag ? nil : knownName(key)
        }
    }

    private static func isDisabled(_ value: Any) -> Bool {
        if value is NSNull { return true }
        if let number = value as? NSNumber { return number.doubleValue == 0 }
        if let text = value as? String { return ["", "0", "false", "no"].contains(text.trimmed.lowercased()) }
        return false
    }

    private static func hasDisabledFlag(_ fields: [String: Any]) -> Bool {
        ["supported", "issupported", "enabled"].compactMap { fields[$0] }.contains { isDisabled($0) }
    }

    private static func isPrice(_ value: Any) -> Bool {
        if let number = value as? NSNumber { return number.doubleValue >= 0 }
        if let text = value as? String { return text.contains(where: \.isNumber) }
        return false
    }

    private static func label(_ text: String) -> String? {
        let value = HTMLText.plain(text)
        guard !isPlaceholder(value) else { return nil }
        if let platform = identifiedPlatform(value) { return platform }
        guard platformURL(value) == nil, !value.contains("/"), !value.contains(":"),
              !isImageFilename(value), value.contains(where: \.isLetter), value.count <= 40 else { return nil }
        return value
    }

    private static func isPlaceholder(_ value: String) -> Bool {
        ["", "platform", "platforms", "console", "主机游戏", "暂无", "未知", "unknown", "null", "none", "n/a", "true", "false"]
            .contains(value.lowercased())
    }

    private static func identifiedPlatform(_ text: String) -> String? {
        if let url = platformURL(text) {
            if url.scheme?.lowercased() == "steam" { return "Steam" }
            if let host = url.host?.lowercased(), let store = storeHosts.first(where: { matches(host, domain: $0.0) }) {
                return store.1
            }
            return url.deletingPathExtension().pathComponents.reversed().lazy.compactMap { knownName($0) }.first
        }
        if text.hasPrefix("/") || isImageFilename(text) {
            return text.split(separator: "?").first?.split(separator: "/").last
                .flatMap { knownName((String($0) as NSString).deletingPathExtension) }
        }
        return knownName(text)
    }

    private static func knownName(_ text: String) -> String? {
        let lower = text.lowercased()
        let key = normalizedKey(lower)
        let tokens = Set(lower.split { !$0.isLetter && !$0.isNumber }.map(String.init))
        if key.contains("rockstar") || key == "r星" || lower.trimmingCharacters(in: .whitespacesAndNewlines) == "r*" {
            return "Rockstar Games"
        }
        if key.contains("playstation") || !tokens.isDisjoint(with: ["ps", "ps2", "ps3", "ps4", "ps5", "psn", "psp", "psvita"]) { return "PlayStation" }
        if key.contains("xbox") { return "Xbox" }
        if key.contains("steam") { return "Steam" }
        if key.contains("epic") || tokens.contains("egs") { return "Epic Games" }
        if key.contains("switch") || ["ns", "nintendo", "nintendoeshop"].contains(key) { return "Nintendo Switch" }
        if key.contains("wegame") { return "WeGame" }
        if key.contains("battlenet") { return "Battle.net" }
        if key.contains("ubisoft") || key.contains("uplay") { return "Ubisoft Connect" }
        if tokens.contains("gog") { return "GOG" }
        if tokens.contains("origin") { return "Origin" }
        if !tokens.isDisjoint(with: ["macos", "osx", "mac"]) { return "macOS" }
        if tokens.contains("linux") { return "Linux" }
        if tokens.contains("android") { return "Android" }
        if key.contains("windows") || !tokens.isDisjoint(with: ["win", "win7", "win8", "win10", "win11"]) {
            return "Windows"
        }
        if tokens.contains("pc") { return "PC" }
        if ["ios", "iphone", "ipad"].contains(key) { return "iOS" }
        if key == "vr" { return "VR" }
        if ["ea", "eaapp"].contains(key) { return "EA app" }
        return nil
    }

    private static func platformURL(_ text: String) -> URL? {
        let url = URL(string: text.hasPrefix("//") ? "https:" + text : text)
        guard let scheme = url?.scheme?.lowercased(), ["https", "http", "steam"].contains(scheme) else { return nil }
        return url
    }

    private static func isImageFilename(_ text: String) -> Bool {
        let path = text.split(separator: "?").first.map(String.init) ?? text
        return ["png", "svg", "webp", "jpg", "jpeg", "gif", "avif"].contains((path as NSString).pathExtension.lowercased())
    }

    private static func matches(_ host: String, domain: String) -> Bool {
        host == domain || host.hasSuffix("." + domain)
    }

    private static func normalizedFields(_ dictionary: [String: Any]) -> [String: Any] {
        Dictionary(dictionary.map { (normalizedKey($0.key), $0.value) }, uniquingKeysWith: { first, _ in first })
    }

    private static func normalizedKey(_ text: String) -> String {
        text.lowercased().filter { $0.isLetter || $0.isNumber }
    }
}
