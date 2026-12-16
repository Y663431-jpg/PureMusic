import Foundation
import CryptoKit

actor BilibiliCredentialStore {
    struct Credentials: Sendable {
        let cookieHeader: String
        let mixinKey: String
        let updatedAt: Date
        let hasUserAuth: Bool

        var isExpired: Bool {
            Date().timeIntervalSince(updatedAt) > 6 * 3600
        }
    }

    private var cached: Credentials?
    private let session: URLSession

    static let standardUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36"
    static let standardReferer = "https://www.bilibili.com"

    private static let mixinKeyEncTab: [Int] = [
        46, 47, 18, 2, 53, 8, 23, 32, 15, 50, 10, 31, 58, 3, 45, 35,
        27, 43, 5, 49, 33, 9, 42, 19, 29, 28, 14, 39, 12, 38, 41, 13,
        37, 48, 7, 16, 24, 55, 40, 61, 26, 17, 0, 1, 60, 51, 30, 4,
        22, 25, 54, 21, 56, 59, 6, 63, 57, 62, 11, 36, 20, 34, 44, 52
    ]

    init(session: URLSession) {
        self.session = session
    }

    func getCredentials(forceRefresh: Bool = false) async throws -> Credentials {
        let userCookie = BilibiliAuthStore.readStoredUserCookie() ?? ""
        let currentlyHasUserAuth = !userCookie.isEmpty

        if !forceRefresh,
           let cached,
           !cached.isExpired,
           cached.hasUserAuth == currentlyHasUserAuth {
            return cached
        }

        let anonCookie = try await fetchAnonymousCookie()
        let mergedCookie = currentlyHasUserAuth ? "\(anonCookie); \(userCookie)" : anonCookie
        let mixinKey = try await fetchWBIMixinKey(cookieHeader: mergedCookie)
        let fresh = Credentials(
            cookieHeader: mergedCookie,
            mixinKey: mixinKey,
            updatedAt: Date(),
            hasUserAuth: currentlyHasUserAuth
        )
        self.cached = fresh
        return fresh
    }

    func invalidate() {
        cached = nil
    }

    func currentStatusDescription() -> String {
        guard let cached else { return "尚未初始化（首次搜索或播放时自动获取）" }
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        let mode = cached.hasUserAuth ? "已携登录态" : "匿名凭证"
        return "\(mode) · 更新于 \(formatter.string(from: cached.updatedAt))"
    }

    private func fetchAnonymousCookie() async throws -> String {
        guard let spiURL = URL(string: "https://api.bilibili.com/x/frontend/finger/spi") else {
            throw AudioSourceError.invalidURL
        }

        var request = URLRequest(url: spiURL)
        request.setValue(Self.standardUserAgent, forHTTPHeaderField: "User-Agent")
        request.setValue(Self.standardReferer + "/", forHTTPHeaderField: "Referer")
        request.setValue("application/json, text/plain, */*", forHTTPHeaderField: "Accept")
        request.setValue("zh-CN,zh;q=0.9", forHTTPHeaderField: "Accept-Language")

        let (data, response) = try await session.data(for: request)
        guard let httpResponse = response as? HTTPURLResponse, (200...299).contains(httpResponse.statusCode) else {
            throw AudioSourceError.invalidResponse
        }

        struct SPIResponse: Decodable {
            struct SPIData: Decodable {
                let b_3: String?
                let b_4: String?
            }
            let code: Int
            let data: SPIData?
        }

        let decoded = try JSONDecoder().decode(SPIResponse.self, from: data)
        let b3 = decoded.data?.b_3 ?? "\(UUID().uuidString)infoc"
        let b4 = decoded.data?.b_4 ?? ""
        let bNut = String(Int(Date().timeIntervalSince1970))

        var cookiePairs = [
            "buvid3=\(b3)",
            "b_nut=\(bNut)"
        ]
        if !b4.isEmpty {
            cookiePairs.append("buvid4=\(b4)")
        }
        return cookiePairs.joined(separator: "; ")
    }

    private func fetchWBIMixinKey(cookieHeader: String) async throws -> String {
        guard let navURL = URL(string: "https://api.bilibili.com/x/web-interface/nav") else {
            throw AudioSourceError.invalidURL
        }

        var request = URLRequest(url: navURL)
        request.setValue(Self.standardUserAgent, forHTTPHeaderField: "User-Agent")
        request.setValue(Self.standardReferer + "/", forHTTPHeaderField: "Referer")
        request.setValue(cookieHeader, forHTTPHeaderField: "Cookie")

        let (data, response) = try await session.data(for: request)
        guard let httpResponse = response as? HTTPURLResponse, (200...299).contains(httpResponse.statusCode) else {
            throw AudioSourceError.invalidResponse
        }

        struct NavResponse: Decodable {
            struct NavData: Decodable {
                struct WbiImg: Decodable {
                    let img_url: String
                    let sub_url: String
                }
                let wbi_img: WbiImg?
            }
            let data: NavData?
        }

        let decoded = try JSONDecoder().decode(NavResponse.self, from: data)
        guard let wbiImg = decoded.data?.wbi_img else {
            throw AudioSourceError.wbiKeyUnavailable
        }

        let imgKey = Self.extractKeyName(from: wbiImg.img_url)
        let subKey = Self.extractKeyName(from: wbiImg.sub_url)
        let rawKey = imgKey + subKey
        guard !rawKey.isEmpty else {
            throw AudioSourceError.wbiKeyUnavailable
        }

        let chars = Array(rawKey)
        let mixed = Self.mixinKeyEncTab.compactMap { index -> Character? in
            index < chars.count ? chars[index] : nil
        }
        return String(mixed.prefix(32))
    }

    private static func extractKeyName(from urlString: String) -> String {
        guard let lastSegment = urlString.split(separator: "/").last else { return "" }
        if let dotIndex = lastSegment.firstIndex(of: ".") {
            return String(lastSegment[..<dotIndex])
        }
        return String(lastSegment)
    }
}

final class BilibiliAudioSource: AudioSourceProtocol, @unchecked Sendable {
    let id = "bilibili"
    let name = "Bilibili 高码率音频源"

    private let session: URLSession
    private let credentialStore: BilibiliCredentialStore

    private static let rfc3986Allowed: CharacterSet = {
        var set = CharacterSet.alphanumerics
        set.insert(charactersIn: "-._~")
        return set
    }()

    init() {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 30
        config.httpCookieAcceptPolicy = .never
        config.httpShouldSetCookies = false
        let urlSession = URLSession(configuration: config)
        self.session = urlSession
        self.credentialStore = BilibiliCredentialStore(session: urlSession)
    }

    func refreshCredentials() async throws {
        _ = try await credentialStore.getCredentials(forceRefresh: true)
    }

    func invalidateCredentials() async {
        await credentialStore.invalidate()
    }

    func credentialStatus() async -> String {
        await credentialStore.currentStatusDescription()
    }

    func search(
        keyword: String,
        page: Int = 1,
        preference: SearchPreference = .highQualityMusic
    ) async throws -> [Track] {
        let trimmed = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw AudioSourceError.emptyKeyword
        }

        var params: [String: String] = [
            "search_type": "video",
            "keyword": trimmed,
            "page": String(max(1, page)),
            "page_size": "25"
        ]
        if preference == .highQualityMusic {
            params["order"] = "click"
        }

        let data = try await performWBIRequest(
            endpoint: "https://api.bilibili.com/x/web-interface/wbi/search/type",
            params: params
        )

        struct SearchResponse: Decodable {
            struct SearchData: Decodable {
                let result: [SearchVideoItem]?
            }
            struct SearchVideoItem: Decodable {
                let bvid: String?
                let title: String?
                let author: String?
                let pic: String?
                let duration: String?
                let play: Int?
            }
            let code: Int
            let message: String?
            let data: SearchData?
        }

        let decoded: SearchResponse
        do {
            decoded = try JSONDecoder().decode(SearchResponse.self, from: data)
        } catch {
            throw AudioSourceError.decodingFailed(error.localizedDescription)
        }

        if decoded.code != 0 {
            throw AudioSourceError.apiError(decoded.code, decoded.message ?? "搜索失败")
        }

        let items = decoded.data?.result ?? []
        var tracks: [Track] = items.compactMap { item -> Track? in
            guard let bvid = item.bvid, !bvid.isEmpty else { return nil }
            let cleanTitle = Self.stripHTML(item.title ?? "未知标题")
            let author = Self.stripHTML(item.author ?? "未知作者")
            let pic = Self.normalizeImageURL(item.pic ?? "")
            let duration = Self.parseDuration(item.duration ?? "0:00")
            return Track(
                bvid: bvid,
                title: cleanTitle,
                artist: author,
                coverURLString: pic,
                duration: duration,
                sourceID: id,
                playCount: item.play
            )
        }

        if preference == .highQualityMusic {
            // 过滤掉时长异常过短（< 45秒）的片段，并优先展示高播放量/无损音乐标签视频
            let filtered = tracks.filter { $0.duration >= 45 || $0.duration == 0 }
            if !filtered.isEmpty {
                tracks = filtered
            }
            tracks.sort { lhs, rhs in
                let lScore = Self.musicQualityScore(for: lhs)
                let rScore = Self.musicQualityScore(for: rhs)
                if lScore != rScore { return lScore > rScore }
                return (lhs.playCount ?? 0) > (rhs.playCount ?? 0)
            }
        }

        return tracks
    }

    func resolveStream(for track: Track) async throws -> ResolvedAudioStream {
        let cid: Int
        if let existingCid = track.cid, existingCid > 0 {
            cid = existingCid
        } else {
            cid = try await fetchFirstCID(bvid: track.bvid)
        }

        // 强制开启 fnval=4048 & fourk=1 以返回高码率 AAC、杜比与 Hi-Res FLAC 音频轨
        let params: [String: String] = [
            "bvid": track.bvid,
            "cid": String(cid),
            "qn": "120",
            "fnval": "4048",
            "fnver": "0",
            "fourk": "1"
        ]

        let data = try await performWBIRequest(
            endpoint: "https://api.bilibili.com/x/player/wbi/playurl",
            params: params
        )

        struct PlayURLResponse: Decodable {
            struct PlayData: Decodable {
                let dash: DashInfo?
            }
            struct DashInfo: Decodable {
                let audio: [DashAudioStream]?
                let flac: FlacWrapper?
                let dolby: DolbyWrapper?
            }
            struct FlacWrapper: Decodable {
                let display: Bool?
                let audio: DashAudioStream?
            }
            struct DolbyWrapper: Decodable {
                let type: Int?
                let audio: [DashAudioStream]?
            }
            struct DashAudioStream: Decodable {
                let id: Int?
                let baseUrl: String?
                let base_url: String?
                let backupUrl: [String]?
                let backup_url: [String]?
                let bandwidth: Int?
                let mimeType: String?
                let mime_type: String?
                let codecs: String?

                var resolvedBaseURL: String? { baseUrl ?? base_url }
                var resolvedBackupURLs: [String] { backupUrl ?? backup_url ?? [] }
                var resolvedMimeType: String { mimeType ?? mime_type ?? "" }
            }
            let code: Int
            let message: String?
            let data: PlayData?
        }

        let decoded: PlayURLResponse
        do {
            decoded = try JSONDecoder().decode(PlayURLResponse.self, from: data)
        } catch {
            throw AudioSourceError.decodingFailed(error.localizedDescription)
        }

        if decoded.code != 0 {
            throw AudioSourceError.apiError(decoded.code, decoded.message ?? "获取音频流失败")
        }

        var orderedCandidates: [AudioStreamCandidate] = []

        // 1. 最高优先级：Hi-Res 无损 FLAC (dash.flac.audio, id 30251)
        if let flacAudio = decoded.data?.dash?.flac?.audio,
           let urlStr = flacAudio.resolvedBaseURL,
           let url = URL(string: urlStr) {
            let backups = flacAudio.resolvedBackupURLs.compactMap { URL(string: $0) }
            orderedCandidates.append(
                AudioStreamCandidate(
                    url: url,
                    backupURLs: backups,
                    qualityLabel: "Hi-Res FLAC",
                    shortQualityLabel: "Hi-Res",
                    bandwidth: flacAudio.bandwidth ?? 0,
                    streamID: flacAudio.id ?? 30251
                )
            )
        }

        // 2. 次高优先级：杜比音频 (dash.dolby.audio, id 30250)
        if let dolbyList = decoded.data?.dash?.dolby?.audio {
            let sortedDolby = dolbyList.sorted { ($0.bandwidth ?? 0) > ($1.bandwidth ?? 0) }
            for dolbyAudio in sortedDolby {
                guard let urlStr = dolbyAudio.resolvedBaseURL,
                      let url = URL(string: urlStr)
                else { continue }
                let backups = dolbyAudio.resolvedBackupURLs.compactMap { URL(string: $0) }
                orderedCandidates.append(
                    AudioStreamCandidate(
                        url: url,
                        backupURLs: backups,
                        qualityLabel: "Dolby Audio",
                        shortQualityLabel: "Dolby",
                        bandwidth: dolbyAudio.bandwidth ?? 0,
                        streamID: dolbyAudio.id ?? 30250
                    )
                )
            }
        }

        // 3. 标准 DASH 音频轨：严格按 id（30280 > 30232 > 30216）与 bandwidth 降序排列，严禁默认选 30216 64K
        let dashAudios = (decoded.data?.dash?.audio ?? []).sorted { lhs, rhs in
            let lID = lhs.id ?? 0
            let rID = rhs.id ?? 0
            if lID != rID { return lID > rID }
            return (lhs.bandwidth ?? 0) > (rhs.bandwidth ?? 0)
        }

        for stream in dashAudios {
            guard let urlStr = stream.resolvedBaseURL,
                  let url = URL(string: urlStr)
            else { continue }
            let backups = stream.resolvedBackupURLs.compactMap { URL(string: $0) }
            let streamID = stream.id ?? 0
            let bandwidth = stream.bandwidth ?? 0
            let (label, shortLabel) = Self.qualityLabels(forStreamID: streamID, bandwidth: bandwidth)
            orderedCandidates.append(
                AudioStreamCandidate(
                    url: url,
                    backupURLs: backups,
                    qualityLabel: label,
                    shortQualityLabel: shortLabel,
                    bandwidth: bandwidth,
                    streamID: streamID
                )
            )
        }

        guard let best = orderedCandidates.first else {
            throw AudioSourceError.streamNotFound
        }

        let playbackHeaders: [String: String] = [
            "Referer": BilibiliCredentialStore.standardReferer,
            "User-Agent": BilibiliCredentialStore.standardUserAgent
        ]

        return ResolvedAudioStream(
            url: best.url,
            headers: playbackHeaders,
            backupURLs: best.backupURLs,
            qualityLabel: best.qualityLabel,
            shortQualityLabel: best.shortQualityLabel,
            candidates: orderedCandidates
        )
    }

    // MARK: - Private Helpers

    private static func qualityLabels(forStreamID id: Int, bandwidth: Int) -> (String, String) {
        switch id {
        case 30251:
            return ("Hi-Res FLAC", "Hi-Res")
        case 30250:
            return ("Dolby Audio", "Dolby")
        case 30280:
            return ("192K AAC", "192K")
        case 30232:
            return ("132K AAC", "132K")
        case 30216:
            return ("64K AAC", "64K")
        default:
            let kbps = max(64, Int((Double(bandwidth) / 1000.0).rounded()))
            return ("\(kbps)K AAC", "\(kbps)K")
        }
    }

    private static func musicQualityScore(for track: Track) -> Int {
        let title = track.title.lowercased()
        var score = 0
        let boostKeywords = ["hi-res", "hires", "flac", "无损", "高音质", "杜比", "dolby", "纯享", "完整版", "官方mv", "mv", "live", "cd"]
        for word in boostKeywords where title.contains(word) {
            score += 2
        }
        // 标准歌曲时长（1.5分钟 ~ 8分钟）加权
        if track.duration >= 90 && track.duration <= 480 {
            score += 2
        }
        if (track.playCount ?? 0) >= 100_000 {
            score += 2
        } else if (track.playCount ?? 0) >= 10_000 {
            score += 1
        }
        return score
    }

    private func fetchFirstCID(bvid: String) async throws -> Int {
        let credentials = try await credentialStore.getCredentials()
        guard let url = URL(string: "https://api.bilibili.com/x/player/pagelist?bvid=\(bvid)") else {
            throw AudioSourceError.invalidURL
        }

        var request = URLRequest(url: url)
        request.setValue(BilibiliCredentialStore.standardUserAgent, forHTTPHeaderField: "User-Agent")
        request.setValue(BilibiliCredentialStore.standardReferer + "/", forHTTPHeaderField: "Referer")
        request.setValue(credentials.cookieHeader, forHTTPHeaderField: "Cookie")

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw AudioSourceError.invalidResponse
        }
        guard (200...299).contains(http.statusCode) else {
            throw AudioSourceError.httpError(http.statusCode)
        }

        struct PageListResponse: Decodable {
            struct PageItem: Decodable {
                let cid: Int
            }
            let code: Int
            let message: String?
            let data: [PageItem]?
        }

        let decoded = try JSONDecoder().decode(PageListResponse.self, from: data)
        if decoded.code != 0 {
            throw AudioSourceError.apiError(decoded.code, decoded.message ?? "获取视频分P失败")
        }
        guard let cid = decoded.data?.first?.cid else {
            throw AudioSourceError.streamNotFound
        }
        return cid
    }

    private func performWBIRequest(
        endpoint: String,
        params: [String: String],
        retryOn412: Bool = true
    ) async throws -> Data {
        let credentials = try await credentialStore.getCredentials(forceRefresh: !retryOn412)
        let signedQuery = Self.signWBI(params: params, mixinKey: credentials.mixinKey)

        guard let url = URL(string: "\(endpoint)?\(signedQuery)") else {
            throw AudioSourceError.invalidURL
        }

        var request = URLRequest(url: url)
        request.setValue(BilibiliCredentialStore.standardUserAgent, forHTTPHeaderField: "User-Agent")
        request.setValue(BilibiliCredentialStore.standardReferer + "/", forHTTPHeaderField: "Referer")
        request.setValue(credentials.cookieHeader, forHTTPHeaderField: "Cookie")
        request.setValue("application/json, text/plain, */*", forHTTPHeaderField: "Accept")
        request.setValue("zh-CN,zh;q=0.9", forHTTPHeaderField: "Accept-Language")

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw AudioSourceError.invalidResponse
        }

        if http.statusCode == 412 && retryOn412 {
            await credentialStore.invalidate()
            return try await performWBIRequest(endpoint: endpoint, params: params, retryOn412: false)
        }

        guard (200...299).contains(http.statusCode) else {
            throw AudioSourceError.httpError(http.statusCode)
        }

        if retryOn412,
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let code = json["code"] as? Int,
           code == -412 {
            await credentialStore.invalidate()
            return try await performWBIRequest(endpoint: endpoint, params: params, retryOn412: false)
        }

        return data
    }

    static func signWBI(params: [String: String], mixinKey: String) -> String {
        var allParams = params
        allParams["wts"] = String(Int(Date().timeIntervalSince1970))

        let forbiddenChars = CharacterSet(charactersIn: "!'()*")
        let sortedKeys = allParams.keys.sorted()

        let query = sortedKeys.map { key -> String in
            let rawValue = allParams[key] ?? ""
            let filtered = rawValue.unicodeScalars.filter { !forbiddenChars.contains($0) }
            let cleanValue = String(String.UnicodeScalarView(filtered))
            let encodedKey = encodeRFC3986(key)
            let encodedValue = encodeRFC3986(cleanValue)
            return "\(encodedKey)=\(encodedValue)"
        }.joined(separator: "&")

        let digest = Insecure.MD5.hash(data: Data((query + mixinKey).utf8))
        let wRid = digest.map { String(format: "%02x", $0) }.joined()
        return "\(query)&w_rid=\(wRid)"
    }

    private static func encodeRFC3986(_ string: String) -> String {
        string.addingPercentEncoding(withAllowedCharacters: rfc3986Allowed) ?? string
    }

    private static func stripHTML(_ raw: String) -> String {
        var text = raw.replacingOccurrences(
            of: "<[^>]+>",
            with: "",
            options: .regularExpression
        )
        let entities: [(String, String)] = [
            ("&amp;", "&"),
            ("&lt;", "<"),
            ("&gt;", ">"),
            ("&quot;", "\""),
            ("&#39;", "'"),
            ("&apos;", "'"),
            ("&nbsp;", " ")
        ]
        for (entity, replacement) in entities {
            text = text.replacingOccurrences(of: entity, with: replacement)
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func normalizeImageURL(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("//") {
            return "https:" + trimmed
        }
        if trimmed.hasPrefix("http://") {
            return "https://" + trimmed.dropFirst(7)
        }
        return trimmed
    }

    private static func parseDuration(_ text: String) -> TimeInterval {
        let parts = text.split(separator: ":").compactMap { Double($0) }
        switch parts.count {
        case 2:
            return parts[0] * 60 + parts[1]
        case 3:
            return parts[0] * 3600 + parts[1] * 60 + parts[2]
        default:
            return Double(text) ?? 0
        }
    }
}
