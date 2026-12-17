import Foundation
import Combine
import Security

/// 登录状态。cookie 只存在 Keychain（仅本设备、首次解锁后可用、不同步、不备份），不放 UserDefaults。
final class AuthStore: ObservableObject {
    static let shared = AuthStore()
    private static let account = "weybox.cookie"
    private static let maxCookieLength = 8192

    @Published private(set) var isLoggedIn: Bool
    @Published private(set) var isReady: Bool
    private let stateLock = NSLock()
    private var cachedCookie = ""
    private var readinessResolved = false
    private var readinessWaiters: [CheckedContinuation<Void, Never>] = []

    private init() {
        isLoggedIn = false
        isReady = false
        let account = AuthStore.account

        // Keychain/legacy migration can be slow on a real watch. Do not hold the
        // main thread before SwiftUI presents the first screen.
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            Keychain.migrateLegacy(to: account)
            let cookie = Keychain.get(account)
            let loggedIn = CookieParser.hasSession(cookie)
            DispatchQueue.main.async {
                guard let self else { return }
                self.finishRestoring(cookie: cookie, loggedIn: loggedIn)
            }
        }
    }

    /// 供网络层直接读取（可在任何线程调用）
    static var cookie: String { shared.readCookie() }

    /// 网络请求等 Keychain 恢复完成后再读取已保存的 Cookie。
    /// 首屏照常先显示；只暂停依赖登录态的网络请求。
    func waitUntilReady() async {
        await withCheckedContinuation { continuation in
            stateLock.lock()
            if readinessResolved {
                stateLock.unlock()
                continuation.resume()
            } else {
                readinessWaiters.append(continuation)
                stateLock.unlock()
            }
        }
    }

    private func readCookie() -> String {
        stateLock.lock()
        defer { stateLock.unlock() }
        return cachedCookie
    }

    /// Call on the main queue so SwiftUI observes the state change on its UI thread.
    private func finishRestoring(cookie: String, loggedIn: Bool) {
        stateLock.lock()
        cachedCookie = cookie
        stateLock.unlock()

        isLoggedIn = loggedIn
        isReady = true

        stateLock.lock()
        readinessResolved = true
        let waiters = readinessWaiters
        readinessWaiters.removeAll()
        stateLock.unlock()
        waiters.forEach { $0.resume() }
    }

    var userId: String {
        guard let id = CookieParser.value(for: "user_heybox_id", in: AuthStore.cookie),
              id.utf8.allSatisfy({ $0 >= 48 && $0 <= 57 }) else { return "" }
        return id
    }

    /// 入库前确认是完整登录 Cookie，并限制长度和控制字符，避免显示虚假的登录状态。
    static func isValid(cookie: String) -> Bool {
        !cookie.isEmpty
            && cookie.count <= maxCookieLength
            && !cookie.unicodeScalars.contains { $0.value < 0x20 || $0.value == 0x7F }
            && CookieParser.hasSession(cookie)
    }

    /// 请在主线程调用。返回是否真的保存成功（失败时保持未登录，不会出现"显示已登录但没有凭据"）
    @discardableResult
    func save(cookie: String) -> Bool {
        guard AuthStore.isValid(cookie: cookie), Keychain.set(cookie, for: AuthStore.account) else {
            return false
        }
        finishRestoring(cookie: cookie, loggedIn: true)
        return true
    }

    func logout() {
        Keychain.delete(AuthStore.account)
        finishRestoring(cookie: "", loggedIn: false)
    }
}

enum Keychain {
    private static let service = "app.weybox.watch"

    private static func base(_ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account,
         kSecAttrSynchronizable as String: false]
    }

    @discardableResult
    static func set(_ value: String, for account: String) -> Bool {
        delete(account)
        var item = base(account)
        item[kSecValueData as String] = Data(value.utf8)
        // 只在本设备、首次解锁后可读；不会进入备份，也不会同步到其他设备
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        return SecItemAdd(item as CFDictionary, nil) == errSecSuccess
    }

    static func delete(_ account: String) {
        SecItemDelete(base(account) as CFDictionary)
    }

    static func get(_ account: String) -> String {
        var query = base(account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &out) == errSecSuccess,
              let data = out as? Data else { return "" }
        return String(data: data, encoding: .utf8) ?? ""
    }

    /// 旧版本的条目：存放时用的 service / account 名字不同（最早没有 service，后来是 app.heybox.watch）。
    /// 迁移到新条目并删除旧条目，免得升级后要重新登录。
    static func migrateLegacy(to account: String) {
        guard get(account).isEmpty else { return }
        let legacyAccounts = ["heywear.cookie"]
        let legacyServices: [String?] = ["app.heybox.watch", nil]
        for acc in legacyAccounts {
            for svc in legacyServices {
                var query: [String: Any] = [
                    kSecClass as String: kSecClassGenericPassword,
                    kSecAttrAccount as String: acc
                ]
                if let svc { query[kSecAttrService as String] = svc }
                var lookup = query
                lookup[kSecReturnData as String] = true
                lookup[kSecMatchLimit as String] = kSecMatchLimitOne
                var out: AnyObject?
                guard SecItemCopyMatching(lookup as CFDictionary, &out) == errSecSuccess,
                      let data = out as? Data,
                      let value = String(data: data, encoding: .utf8), !value.isEmpty else { continue }
                if set(value, for: account) {
                    SecItemDelete(query as CFDictionary)
                }
                return
            }
        }
    }
}

struct QRLogin {
    let url: String   // QR 碼的內容
    let key: String   // 輪詢用的 qr 參數
}

enum QRState {
    case waiting
    case scanned
    case success(cookie: String)
}

/// 對應 CookieUtil.parseAndClean：把 Set-Cookie 整理成 "a=b; c=d"
enum CookieParser {
    static func value(for name: String, in cookie: String) -> String? {
        for part in cookie.split(separator: ";", omittingEmptySubsequences: true) {
            let item = part.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let separator = item.firstIndex(of: "=") else { continue }
            let key = String(item[..<separator]).trimmingCharacters(in: .whitespacesAndNewlines)
            guard key == name else { continue }
            let value = String(item[item.index(after: separator)...]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !value.isEmpty { return value }
        }
        return nil
    }

    static func clean(_ http: HTTPURLResponse) -> String {
        var fields: [String: String] = [:]
        for (k, v) in http.allHeaderFields {
            if let k = k as? String, let v = v as? String { fields[k] = v }
        }
        if let url = http.url {
            let cookies = HTTPCookie.cookies(withResponseHeaderFields: fields, for: url)
            if !cookies.isEmpty {
                return cookies.map { "\($0.name)=\($0.value)" }.joined(separator: "; ")
            }
        }
        // 後備：自己拆分被合併成一行的 Set-Cookie
        guard let raw = fields.first(where: { $0.key.lowercased() == "set-cookie" })?.value else { return "" }
        let sep = "\u{1}"
        let parts = raw
            .replacingOccurrences(of: ",\\s*(?=[\\w-]+=)", with: sep, options: .regularExpression)
            .components(separatedBy: sep)
        return parts
            .compactMap { $0.split(separator: ";").first.map { String($0).trimmed } }
            .filter { !$0.isEmpty }
            .joined(separator: "; ")
    }

    /// 登入成功的標誌：有非空的 user_pkey
    static func hasSession(_ cookie: String) -> Bool {
        value(for: "user_pkey", in: cookie) != nil
    }
}
