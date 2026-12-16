import Foundation
import Security
import Combine

struct BilibiliAccountProfile: Codable, Equatable {
    let username: String
    let isVIP: Bool
    let vipLabel: String
}

struct BilibiliQRCodeSession: Sendable {
    let url: String
    let qrcodeKey: String
}

enum BilibiliQRPollState: Sendable {
    case waitingScan
    case scannedPendingConfirm
    case expired
    case success(cookieHeader: String)
    case failed(String)
}

enum KeychainStorage {
    private static let service = "com.personal.puremusic.bilibili"

    static func save(_ value: String, account: String) {
        let data = Data(value.utf8)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(query as CFDictionary)

        var insertQuery = query
        insertQuery[kSecValueData as String] = data
        insertQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        SecItemAdd(insertQuery as CFDictionary, nil)
    }

    static func read(account: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess,
              let data = result as? Data,
              let string = String(data: data, encoding: .utf8),
              !string.isEmpty
        else { return nil }
        return string
    }

    static func delete(account: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(query as CFDictionary)
    }
}

@MainActor
final class BilibiliAuthStore: ObservableObject {
    static let shared = BilibiliAuthStore()

    @Published private(set) var isLoggedIn: Bool = false
    @Published private(set) var profile: BilibiliAccountProfile?
    @Published private(set) var authStatusText: String = "未登录（匿名模式，最高约 132K）"

    private static let cookieAccountKey = "bilibili_user_cookie"
    private let session: URLSession

    private init() {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 15
        config.httpCookieAcceptPolicy = .never
        config.httpShouldSetCookies = false
        self.session = URLSession(configuration: config)

        let existing = Self.readStoredUserCookie()
        self.isLoggedIn = !(existing ?? "").isEmpty
        if self.isLoggedIn {
            self.authStatusText = "已保存登录凭证（验证中...）"
            Task {
                await verifySavedAccount()
            }
        }
    }

    /// 线程安全读取已保存的用户登录 Cookie（可供后台 actor 直接调用）
    nonisolated static func readStoredUserCookie() -> String? {
        KeychainStorage.read(account: cookieAccountKey)
    }

    /// 支持粘贴纯 SESSDATA 值或整段 Cookie 字符串
    func saveManualCookieInput(_ rawInput: String) async -> Result<String, Error> {
        let trimmed = rawInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return .failure(AudioSourceError.apiError(-1, "请输入 SESSDATA 或完整 Cookie"))
        }

        let normalizedCookie: String
        if trimmed.contains("SESSDATA=") {
            normalizedCookie = Self.extractAuthCookiePairs(from: trimmed)
        } else {
            normalizedCookie = "SESSDATA=\(trimmed)"
        }

        KeychainStorage.save(normalizedCookie, account: Self.cookieAccountKey)
        isLoggedIn = true
        await AudioSourceManager.shared.bilibiliSource.invalidateCredentials()
        let verified = await verifySavedAccount()
        if verified {
            let name = profile?.username ?? "B站账号"
            let suffix = (profile?.isVIP == true) ? "（大会员 · 已解锁 Hi-Res/杜比/192K）" : "（已解锁 192K 高码率）"
            return .success("登录成功：\(name)\(suffix)")
        } else {
            return .success("Cookie 已保存（未检测到有效登录态，请检查 SESSDATA 是否过期）")
        }
    }

    func saveLoggedInCookieHeader(_ cookieHeader: String) async {
        let cleaned = Self.extractAuthCookiePairs(from: cookieHeader)
        guard !cleaned.isEmpty else { return }
        KeychainStorage.save(cleaned, account: Self.cookieAccountKey)
        isLoggedIn = true
        await AudioSourceManager.shared.bilibiliSource.invalidateCredentials()
        _ = await verifySavedAccount()
    }

    func logout() {
        KeychainStorage.delete(account: Self.cookieAccountKey)
        isLoggedIn = false
        profile = nil
        authStatusText = "未登录（匿名模式，最高约 132K）"
        Task {
            await AudioSourceManager.shared.bilibiliSource.invalidateCredentials()
        }
        HapticManager.shared.impact(.light)
    }

    @discardableResult
    func verifySavedAccount() async -> Bool {
        guard let userCookie = Self.readStoredUserCookie(), !userCookie.isEmpty else {
            isLoggedIn = false
            profile = nil
            authStatusText = "未登录（匿名模式，最高约 132K）"
            return false
        }

        guard let url = URL(string: "https://api.bilibili.com/x/web-interface/nav") else { return false }
        var request = URLRequest(url: url)
        request.setValue(BilibiliCredentialStore.standardUserAgent, forHTTPHeaderField: "User-Agent")
        request.setValue(BilibiliCredentialStore.standardReferer + "/", forHTTPHeaderField: "Referer")
        request.setValue(userCookie, forHTTPHeaderField: "Cookie")

        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
                return false
            }

            struct NavAccountResp: Decodable {
                struct NavData: Decodable {
                    struct VipLabel: Decodable {
                        let text: String?
                    }
                    let isLogin: Bool?
                    let uname: String?
                    let vipStatus: Int?
                    let vip_label: VipLabel?
                }
                let code: Int
                let data: NavData?
            }

            let decoded = try JSONDecoder().decode(NavAccountResp.self, from: data)
            if decoded.data?.isLogin == true {
                let uname = decoded.data?.uname ?? "B站用户"
                let isVIP = (decoded.data?.vipStatus ?? 0) == 1
                let label = decoded.data?.vip_label?.text ?? (isVIP ? "大会员" : "普通用户")
                let info = BilibiliAccountProfile(username: uname, isVIP: isVIP, vipLabel: label)
                self.profile = info
                self.isLoggedIn = true
                self.authStatusText = isVIP
                    ? "已登录：\(uname) · \(label)（已解锁 Hi-Res / 192K）"
                    : "已登录：\(uname)（已解锁 192K 高码率）"
                return true
            } else {
                self.profile = nil
                self.isLoggedIn = false
                self.authStatusText = "登录凭证已失效，请重新扫码或更新 SESSDATA"
                return false
            }
        } catch {
            self.authStatusText = "已保存凭证（网络验证失败，播放时仍会携带）"
            return false
        }
    }

    // MARK: - Official Bilibili Web QR Login API

    func generateQRCode() async throws -> BilibiliQRCodeSession {
        guard let url = URL(string: "https://passport.bilibili.com/x/passport-login/web/qrcode/generate") else {
            throw AudioSourceError.invalidURL
        }
        var request = URLRequest(url: url)
        request.setValue(BilibiliCredentialStore.standardUserAgent, forHTTPHeaderField: "User-Agent")
        request.setValue(BilibiliCredentialStore.standardReferer + "/", forHTTPHeaderField: "Referer")

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            throw AudioSourceError.invalidResponse
        }

        struct QRGenResp: Decodable {
            struct QRData: Decodable {
                let url: String
                let qrcode_key: String
            }
            let code: Int
            let message: String?
            let data: QRData?
        }

        let decoded = try JSONDecoder().decode(QRGenResp.self, from: data)
        guard decoded.code == 0, let qrData = decoded.data else {
            throw AudioSourceError.apiError(decoded.code, decoded.message ?? "生成二维码失败")
        }
        return BilibiliQRCodeSession(url: qrData.url, qrcodeKey: qrData.qrcode_key)
    }

    func pollQRCode(qrcodeKey: String) async -> BilibiliQRPollState {
        var components = URLComponents(string: "https://passport.bilibili.com/x/passport-login/web/qrcode/poll")
        components?.queryItems = [URLQueryItem(name: "qrcode_key", value: qrcodeKey)]
        guard let url = components?.url else {
            return .failed("无效轮询地址")
        }

        var request = URLRequest(url: url)
        request.setValue(BilibiliCredentialStore.standardUserAgent, forHTTPHeaderField: "User-Agent")
        request.setValue(BilibiliCredentialStore.standardReferer + "/", forHTTPHeaderField: "Referer")

        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
                return .failed("网络状态异常")
            }

            struct QRPollResp: Decodable {
                struct PollData: Decodable {
                    let url: String?
                    let code: Int
                    let message: String?
                }
                let code: Int
                let data: PollData?
            }

            let decoded = try JSONDecoder().decode(QRPollResp.self, from: data)
            guard let pollData = decoded.data else {
                return .failed("响应数据异常")
            }

            switch pollData.code {
            case 86101:
                return .waitingScan
            case 86090:
                return .scannedPendingConfirm
            case 86038:
                return .expired
            case 0:
                var cookieMap: [String: String] = [:]

                // 1. 从 Set-Cookie 响应头解析 SESSDATA / bili_jct / DedeUserID
                if let headerFields = http.allHeaderFields as? [String: String] {
                    let cookies = HTTPCookie.cookies(withResponseHeaderFields: headerFields, for: url)
                    for cookie in cookies {
                        cookieMap[cookie.name] = cookie.value
                    }
                }

                // 2. 同时从回调 url 参数补齐 SESSDATA / bili_jct / DedeUserID
                if let callbackURLStr = pollData.url,
                   let callbackComps = URLComponents(string: callbackURLStr),
                   let items = callbackComps.queryItems {
                    for item in items where ["SESSDATA", "bili_jct", "DedeUserID", "DedeUserID__ckMd5"].contains(item.name) {
                        if let val = item.value, !val.isEmpty {
                            cookieMap[item.name] = val
                        }
                    }
                }

                let merged = cookieMap
                    .map { "\($0.key)=\($0.value)" }
                    .sorted()
                    .joined(separator: "; ")

                guard !merged.isEmpty else {
                    return .failed("登录成功但未提取到 SESSDATA，请尝试手动粘贴 Cookie")
                }
                return .success(cookieHeader: merged)
            default:
                return .failed(pollData.message ?? "状态码 \(pollData.code)")
            }
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    private static func extractAuthCookiePairs(from raw: String) -> String {
        let allowedKeys: Set<String> = [
            "SESSDATA", "bili_jct", "DedeUserID", "DedeUserID__ckMd5", "sid"
        ]
        var found: [String: String] = [:]
        for part in raw.split(separator: ";") {
            let pair = part.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let eqIdx = pair.firstIndex(of: "=") else { continue }
            let key = String(pair[..<eqIdx]).trimmingCharacters(in: .whitespaces)
            let val = String(pair[pair.index(after: eqIdx)...]).trimmingCharacters(in: .whitespaces)
            if allowedKeys.contains(key), !val.isEmpty {
                found[key] = val
            }
        }
        if found.isEmpty {
            return raw.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return found.keys.sorted().compactMap { key in
            found[key].map { "\(key)=\($0)" }
        }.joined(separator: "; ")
    }
}
