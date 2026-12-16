import Foundation

/// 直连 YouTube Music 官方 InnerTube 接口的纯音轨音源。
/// - 搜索：WEB_REMIX（hl=zh-CN, gl=US），默认携带官方 Songs 过滤参数，优先返回官方纯音频与 1080x1080 高清专辑封面。
/// - 播放解析（多客户端顺序回退 + 播放前 Range 探活）：
///   1) ANDROID_VR (1.62.27, Android 12L)：优先提取最高码率 audio/mp4（itag 141 > itag 140 > bitrate>=96k）
///   2) IOS (20.10.4)：优先原生 streamingData.hlsManifestUrl（HLS 音频），其次尝试高码率 audio/mp4
///   3) TVHTML5_SIMPLY_EMBEDDED_PLAYER 与 MWEB 兜底
/// - 所有候选在交给 AVPlayer 前必须通过 Range: bytes=0-1023（或 HLS M3U8）探活收到 HTTP 200/206，403 自动跳过。
final class YouTubeMusicSource: AudioSourceProtocol, @unchecked Sendable {
    let id = "ytmusic"
    let name = "YouTube Music 官方纯音轨"

    private let session: URLSession

    // MARK: - InnerTube Client Constants

    static let webUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36"
    static let androidVRUserAgent = "com.google.android.apps.youtube.vr.oculus/1.62.27 (Linux; U; Android 12L; eureka-user Build/SQ3A.220605.009.A1) gzip"
    static let iosUserAgent = "com.google.ios.youtube/20.10.4 (iPhone16,2; U; CPU iOS 18_3_2 like Mac OS X;)"
    static let tvEmbeddedUserAgent = "Mozilla/5.0 (PlayStation; PlayStation 5/2.26) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/13.0 Safari/605.1.15"
    static let mwebUserAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_3_2 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.3 Mobile/15E148 Safari/604.1"

    private static let webRemixClientVersion = "1.20250101.01.00"
    private static let androidVRClientVersion = "1.62.27"
    private static let iosClientVersion = "20.10.4"
    private static let mwebClientVersion = "2.20250101.01.00"

    /// 官方「歌曲（Songs）」过滤参数
    private static let songsFilterParamsEncoded = "EgWKAQIIAWoKEAMQBBAJEAoQBQ%3D%3D"
    private static let songsFilterParamsRaw = "EgWKAQIIAWoKEAMQBBAJEAoQBQ=="

    init() {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 30
        self.session = URLSession(configuration: config)
    }

    // MARK: - Search (WEB_REMIX)

    func search(
        keyword: String,
        page: Int = 1,
        scope: SearchScope = .songs
    ) async throws -> [Track] {
        let trimmed = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw AudioSourceError.emptyKeyword
        }

        if scope == .songs {
            let primaryTracks = try await performSearchRequest(
                keyword: trimmed,
                params: Self.songsFilterParamsEncoded
            )
            if !primaryTracks.isEmpty {
                return primaryTracks
            }
            let fallbackTracks = try await performSearchRequest(
                keyword: trimmed,
                params: Self.songsFilterParamsRaw
            )
            if !fallbackTracks.isEmpty {
                return fallbackTracks
            }
        }

        return try await performSearchRequest(keyword: trimmed, params: nil)
    }

    private func performSearchRequest(keyword: String, params: String?) async throws -> [Track] {
        guard let url = URL(string: "https://music.youtube.com/youtubei/v1/search?prettyPrint=false") else {
            throw AudioSourceError.invalidURL
        }

        var body: [String: Any] = [
            "context": [
                "client": [
                    "clientName": "WEB_REMIX",
                    "clientVersion": Self.webRemixClientVersion,
                    "hl": "zh-CN",
                    "gl": "US"
                ]
            ],
            "query": keyword
        ]
        if let params {
            body["params"] = params
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(Self.webUserAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("https://music.youtube.com", forHTTPHeaderField: "Origin")
        request.setValue("https://music.youtube.com/", forHTTPHeaderField: "Referer")
        request.setValue("67", forHTTPHeaderField: "X-YouTube-Client-Name")
        request.setValue(Self.webRemixClientVersion, forHTTPHeaderField: "X-YouTube-Client-Version")
        request.setValue("zh-CN,zh;q=0.9,en;q=0.8", forHTTPHeaderField: "Accept-Language")

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw AudioSourceError.invalidResponse
        }
        guard (200...299).contains(http.statusCode) else {
            throw AudioSourceError.httpError(http.statusCode)
        }

        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw AudioSourceError.decodingFailed("搜索响应 JSON 结构无效")
        }

        return parseSearchTracks(from: root)
    }

    // MARK: - Resolve Audio Stream (Multi-Client Fallback + Live Range Probe)

    func resolveStream(for track: Track) async throws -> ResolvedAudioStream {
        // 严格顺序：1) ANDROID_VR -> 2) IOS (HLS 优先) -> 3) TVHTML5_SIMPLY_EMBEDDED_PLAYER -> 4) MWEB
        let clientOrder: [InnerTubePlayerClient] = [
            .androidVR,
            .ios,
            .tvEmbedded,
            .mweb
        ]

        var diagnosticLogs: [String] = []
        var verifiedCandidates: [AudioStreamCandidate] = []
        var seenURLs = Set<String>()

        for client in clientOrder {
            do {
                let fetched = try await fetchPlayerResponse(videoId: track.videoId, client: client)

                // 按当前客户端的策略组装待探活队列：
                // - IOS 优先试原生 HLS（最契合 AVPlayer），再试高码率 audio/mp4
                // - ANDROID_VR / TV / MWEB 优先试高码率 audio/mp4（141 > 140 > >=96K），再试 HLS
                var probeList: [AudioStreamCandidate] = []
                if client == .ios {
                    if let hls = fetched.hlsCandidate {
                        probeList.append(hls)
                    }
                    probeList.append(contentsOf: fetched.mp4Candidates)
                } else {
                    probeList.append(contentsOf: fetched.mp4Candidates)
                    if let hls = fetched.hlsCandidate {
                        probeList.append(hls)
                    }
                }

                if probeList.isEmpty {
                    let reason = fetched.unplayableReason ?? "无可用 audio/mp4 或 HLS 流"
                    diagnosticLogs.append("\(client.displayName): \(reason)")
                    continue
                }

                for candidate in probeList {
                    guard seenURLs.insert(candidate.url.absoluteString).inserted else { continue }

                    let probeResult = await probeStream(candidate)
                    switch probeResult {
                    case .success:
                        verifiedCandidates.append(candidate)
                    case .failure(let reason):
                        diagnosticLogs.append("\(client.displayName)[\(candidate.shortQualityLabel)]: \(reason)")
                    }

                    // 拿到第一条经过探活确认可播的高质量流（或 HLS）后，再把该客户端的其它高码率轨一并附在后面供手动切换即可立即返回
                    if !verifiedCandidates.isEmpty {
                        var finalCandidates = verifiedCandidates
                        for extra in probeList where !seenURLs.contains(extra.url.absoluteString) {
                            // 仅保留非低码率或 HLS 供备选，避免把 48K 挤到前面
                            if extra.isHLS || extra.itag == 141 || extra.itag == 140 || extra.bitrate >= 96_000 {
                                finalCandidates.append(extra)
                            }
                        }
                        let best = finalCandidates[0]
                        return ResolvedAudioStream(
                            url: best.url,
                            headers: best.headers,
                            qualityLabel: best.qualityLabel,
                            shortQualityLabel: best.shortQualityLabel,
                            candidates: finalCandidates
                        )
                    }
                }
            } catch {
                diagnosticLogs.append("\(client.displayName): \(error.localizedDescription)")
            }
        }

        let summary = diagnosticLogs.prefix(3).joined(separator: "；")
        if summary.isEmpty {
            throw AudioSourceError.streamNotFound
        }
        throw AudioSourceError.apiError("所有客户端探活失败（\(summary)）")
    }

    // MARK: - Live Range / HLS Probe (Only HTTP 200 or 206 Passes)

    private enum ProbeOutcome {
        case success
        case failure(String)
    }

    private func probeStream(_ candidate: AudioStreamCandidate) async -> ProbeOutcome {
        var request = URLRequest(url: candidate.url)
        request.httpMethod = "GET"
        request.timeoutInterval = 8
        request.cachePolicy = .reloadIgnoringLocalCacheData
        for (key, value) in candidate.headers {
            request.setValue(value, forHTTPHeaderField: key)
        }

        if !candidate.isHLS {
            request.setValue("bytes=0-1023", forHTTPHeaderField: "Range")
        }

        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                return .failure("非 HTTP 响应")
            }

            if http.statusCode == 403 {
                return .failure("HTTP 403 音频流被拦截")
            }

            guard http.statusCode == 200 || http.statusCode == 206 else {
                return .failure("HTTP \(http.statusCode)")
            }

            if candidate.isHLS {
                let text = String(data: data.prefix(256), encoding: .utf8) ?? ""
                guard text.contains("#EXTM3U") else {
                    return .failure("HLS 内容非有效 M3U8")
                }
                return .success
            } else {
                let contentType = (http.value(forHTTPHeaderField: "Content-Type") ?? "").lowercased()
                if contentType.contains("text/html") {
                    return .failure("返回了 HTML 拦截页")
                }
                guard !data.isEmpty else {
                    return .failure("探活返回空数据")
                }
                return .success
            }
        } catch let urlError as URLError {
            return .failure("网络错误(\(urlError.code.rawValue)): \(urlError.localizedDescription)")
        } catch {
            return .failure(error.localizedDescription)
        }
    }

    // MARK: - Static Lyrics Fallback (YouTube Music /next + /browse)

    func fetchStaticLyrics(videoId: String) async -> String? {
        guard let browseId = await fetchLyricsBrowseID(videoId: videoId) else {
            return nil
        }
        return await fetchLyricsText(browseId: browseId)
    }

    private func fetchLyricsBrowseID(videoId: String) async -> String? {
        guard let url = URL(string: "https://music.youtube.com/youtubei/v1/next?prettyPrint=false") else {
            return nil
        }

        let body: [String: Any] = [
            "context": [
                "client": [
                    "clientName": "WEB_REMIX",
                    "clientVersion": Self.webRemixClientVersion,
                    "hl": "zh-CN",
                    "gl": "US"
                ]
            ],
            "videoId": videoId,
            "isAudioOnly": true
        ]

        guard let bodyData = try? JSONSerialization.data(withJSONObject: body) else { return nil }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = bodyData
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(Self.webUserAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("https://music.youtube.com", forHTTPHeaderField: "Origin")
        request.setValue("https://music.youtube.com/", forHTTPHeaderField: "Referer")
        request.setValue("67", forHTTPHeaderField: "X-YouTube-Client-Name")
        request.setValue(Self.webRemixClientVersion, forHTTPHeaderField: "X-YouTube-Client-Version")

        guard let (data, response) = try? await session.data(for: request),
              let http = response as? HTTPURLResponse,
              (200...299).contains(http.statusCode),
              let root = try? JSONSerialization.jsonObject(with: data)
        else { return nil }

        return findLyricsBrowseID(in: root)
    }

    private func fetchLyricsText(browseId: String) async -> String? {
        guard let url = URL(string: "https://music.youtube.com/youtubei/v1/browse?prettyPrint=false") else {
            return nil
        }

        let body: [String: Any] = [
            "context": [
                "client": [
                    "clientName": "WEB_REMIX",
                    "clientVersion": Self.webRemixClientVersion,
                    "hl": "zh-CN",
                    "gl": "US"
                ]
            ],
            "browseId": browseId
        ]

        guard let bodyData = try? JSONSerialization.data(withJSONObject: body) else { return nil }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = bodyData
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(Self.webUserAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("https://music.youtube.com", forHTTPHeaderField: "Origin")
        request.setValue("https://music.youtube.com/", forHTTPHeaderField: "Referer")
        request.setValue("67", forHTTPHeaderField: "X-YouTube-Client-Name")
        request.setValue(Self.webRemixClientVersion, forHTTPHeaderField: "X-YouTube-Client-Version")

        guard let (data, response) = try? await session.data(for: request),
              let http = response as? HTTPURLResponse,
              (200...299).contains(http.statusCode),
              let root = try? JSONSerialization.jsonObject(with: data)
        else { return nil }

        return findDescriptionShelfText(in: root)
    }

    // MARK: - Player Client Implementation

    private enum InnerTubePlayerClient {
        case androidVR
        case ios
        case tvEmbedded
        case mweb

        var displayName: String {
            switch self {
            case .androidVR: return "ANDROID_VR"
            case .ios: return "IOS"
            case .tvEmbedded: return "TV_EMBED"
            case .mweb: return "MWEB"
            }
        }

        var userAgent: String {
            switch self {
            case .androidVR: return YouTubeMusicSource.androidVRUserAgent
            case .ios: return YouTubeMusicSource.iosUserAgent
            case .tvEmbedded: return YouTubeMusicSource.tvEmbeddedUserAgent
            case .mweb: return YouTubeMusicSource.mwebUserAgent
            }
        }

        var clientNameHeader: String {
            switch self {
            case .androidVR: return "28"
            case .ios: return "5"
            case .tvEmbedded: return "85"
            case .mweb: return "2"
            }
        }

        var clientVersion: String {
            switch self {
            case .androidVR: return YouTubeMusicSource.androidVRClientVersion
            case .ios: return YouTubeMusicSource.iosClientVersion
            case .tvEmbedded: return "2.0"
            case .mweb: return YouTubeMusicSource.mwebClientVersion
            }
        }

        func buildContext() -> [String: Any] {
            switch self {
            case .androidVR:
                return [
                    "client": [
                        "clientName": "ANDROID_VR",
                        "clientVersion": YouTubeMusicSource.androidVRClientVersion,
                        "deviceMake": "Oculus",
                        "deviceModel": "Quest 3",
                        "osName": "Android",
                        "osVersion": "12L",
                        "androidSdkVersion": 32,
                        "hl": "zh-CN",
                        "gl": "US"
                    ]
                ]
            case .ios:
                return [
                    "client": [
                        "clientName": "IOS",
                        "clientVersion": YouTubeMusicSource.iosClientVersion,
                        "deviceMake": "Apple",
                        "deviceModel": "iPhone16,2",
                        "osName": "iPhone",
                        "osVersion": "18.3.2.22D82",
                        "hl": "zh-CN",
                        "gl": "US"
                    ]
                ]
            case .tvEmbedded:
                return [
                    "client": [
                        "clientName": "TVHTML5_SIMPLY_EMBEDDED_PLAYER",
                        "clientVersion": "2.0",
                        "hl": "zh-CN",
                        "gl": "US"
                    ],
                    "thirdParty": [
                        "embedUrl": "https://www.youtube.com"
                    ]
                ]
            case .mweb:
                return [
                    "client": [
                        "clientName": "MWEB",
                        "clientVersion": YouTubeMusicSource.mwebClientVersion,
                        "hl": "zh-CN",
                        "gl": "US"
                    ]
                ]
            }
        }
    }

    private struct PlayerFetchResult {
        let mp4Candidates: [AudioStreamCandidate]
        let hlsCandidate: AudioStreamCandidate?
        let unplayableReason: String?
    }

    private func fetchPlayerResponse(
        videoId: String,
        client: InnerTubePlayerClient
    ) async throws -> PlayerFetchResult {
        guard let url = URL(string: "https://youtubei.googleapis.com/youtubei/v1/player?prettyPrint=false") else {
            throw AudioSourceError.invalidURL
        }

        let body: [String: Any] = [
            "context": client.buildContext(),
            "videoId": videoId,
            "contentCheckOk": true,
            "racyCheckOk": true
        ]

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(client.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue(client.clientNameHeader, forHTTPHeaderField: "X-YouTube-Client-Name")
        request.setValue(client.clientVersion, forHTTPHeaderField: "X-YouTube-Client-Version")
        request.setValue("zh-CN,zh;q=0.9,en;q=0.8", forHTTPHeaderField: "Accept-Language")

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw AudioSourceError.invalidResponse
        }
        guard (200...299).contains(http.statusCode) else {
            throw AudioSourceError.httpError(http.statusCode)
        }

        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw AudioSourceError.decodingFailed("player 响应 JSON 无效")
        }

        let playabilityStatus = root["playabilityStatus"] as? [String: Any]
        let status = playabilityStatus?["status"] as? String ?? ""
        let reason = playabilityStatus?["reason"] as? String

        let headers = ["User-Agent": client.userAgent]
        var highQualityMP4: [AudioStreamCandidate] = []
        var lowQualityFallbackMP4: [AudioStreamCandidate] = []
        var hlsCandidate: AudioStreamCandidate?

        if let streamingData = root["streamingData"] as? [String: Any] {
            if let adaptiveFormats = streamingData["adaptiveFormats"] as? [[String: Any]] {
                for fmt in adaptiveFormats {
                    guard let urlString = fmt["url"] as? String,
                          !urlString.isEmpty,
                          let streamURL = URL(string: urlString),
                          let mimeType = fmt["mimeType"] as? String
                    else { continue }

                    let lowerMime = mimeType.lowercased()
                    // 只保留 audio/mp4，绝对排除 audio/webm / opus
                    guard lowerMime.contains("audio/mp4"),
                          !lowerMime.contains("webm"),
                          !lowerMime.contains("opus")
                    else { continue }

                    // 跳过自动配音音轨，保留原声轨
                    if let audioTrack = fmt["audioTrack"] as? [String: Any],
                       let isAutoDubbed = audioTrack["isAutoDubbed"] as? Bool,
                       isAutoDubbed {
                        continue
                    }

                    let itag = fmt["itag"] as? Int ?? 0
                    let bitrate = (fmt["averageBitrate"] as? Int) ?? (fmt["bitrate"] as? Int) ?? 0
                    let (label, shortLabel) = Self.qualityLabels(forItag: itag, bitrate: bitrate)

                    let candidate = AudioStreamCandidate(
                        url: streamURL,
                        headers: headers,
                        qualityLabel: label,
                        shortQualityLabel: shortLabel,
                        bitrate: bitrate,
                        itag: itag,
                        isHLS: false
                    )

                    // 严格区分高码率轨（141 / 140 / bitrate >= 96000）与低码率兜底轨（139 或 < 96000）
                    if itag == 141 || itag == 140 || (itag != 139 && bitrate >= 96_000) {
                        highQualityMP4.append(candidate)
                    } else {
                        lowQualityFallbackMP4.append(candidate)
                    }
                }
            }

            if let hlsURLString = streamingData["hlsManifestUrl"] as? String,
               !hlsURLString.isEmpty,
               let hlsURL = URL(string: hlsURLString) {
                hlsCandidate = AudioStreamCandidate(
                    url: hlsURL,
                    headers: headers,
                    qualityLabel: "HLS 音频",
                    shortQualityLabel: "HLS",
                    bitrate: 0,
                    itag: 0,
                    isHLS: true
                )
            }
        }

        // 严格排序：itag 141 (256K) > itag 140 (128K 母带) > 其余 bitrate>=96k 按 bitrate 降序
        highQualityMP4.sort { lhs, rhs in
            let lRank = Self.highQualityRank(lhs)
            let rRank = Self.highQualityRank(rhs)
            if lRank != rRank { return lRank > rRank }
            return lhs.bitrate > rhs.bitrate
        }
        lowQualityFallbackMP4.sort { $0.bitrate > $1.bitrate }

        // 只有高码率 audio/mp4 全都不存在时，才允许降级选 itag 139 / 低码率
        let selectedMP4 = highQualityMP4.isEmpty ? lowQualityFallbackMP4 : highQualityMP4

        let unplayable = (status != "OK" && selectedMP4.isEmpty && hlsCandidate == nil) ? (reason ?? "status=\(status)") : nil
        return PlayerFetchResult(
            mp4Candidates: selectedMP4,
            hlsCandidate: hlsCandidate,
            unplayableReason: unplayable
        )
    }

    private static func highQualityRank(_ candidate: AudioStreamCandidate) -> Int {
        switch candidate.itag {
        case 141: return 300 // 256K AAC
        case 140: return 200 // 128K M4A 官方母带
        default: return 100  // 其余 bitrate >= 96000 的 audio/mp4
        }
    }

    private static func qualityLabels(forItag itag: Int, bitrate: Int) -> (String, String) {
        switch itag {
        case 141:
            return ("256K AAC", "256K")
        case 140:
            return ("128K M4A 母带", "128K")
        case 139:
            return ("48K M4A", "48K")
        default:
            let kbps = max(48, Int((Double(bitrate) / 1000.0).rounded()))
            return ("\(kbps)K M4A", "\(kbps)K")
        }
    }

    // MARK: - Search JSON Parsing Helpers

    private func parseSearchTracks(from root: [String: Any]) -> [Track] {
        var renderers: [[String: Any]] = []
        collectListItemRenderers(in: root, into: &renderers)

        var tracks: [Track] = []
        var seenVideoIDs = Set<String>()

        for item in renderers {
            guard let track = parseTrack(from: item),
                  seenVideoIDs.insert(track.videoId).inserted
            else { continue }
            tracks.append(track)
        }
        return tracks
    }

    private func collectListItemRenderers(in node: Any, into result: inout [[String: Any]]) {
        if let dict = node as? [String: Any] {
            if let renderer = dict["musicResponsiveListItemRenderer"] as? [String: Any] {
                result.append(renderer)
            }
            for (_, value) in dict {
                collectListItemRenderers(in: value, into: &result)
            }
        } else if let array = node as? [Any] {
            for element in array {
                collectListItemRenderers(in: element, into: &result)
            }
        }
    }

    private func parseTrack(from renderer: [String: Any]) -> Track? {
        guard let videoId = extractVideoId(from: renderer), !videoId.isEmpty else {
            return nil
        }

        let flexColumns = renderer["flexColumns"] as? [[String: Any]] ?? []
        guard !flexColumns.isEmpty else { return nil }

        let titleRuns = extractRuns(fromFlexColumn: flexColumns[0])
        let title = titleRuns.compactMap { $0["text"] as? String }.joined().trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return nil }

        var artistParts: [String] = []
        var albumName: String?
        var duration: TimeInterval = 0

        if flexColumns.count > 1 {
            let subtitleRuns = extractRuns(fromFlexColumn: flexColumns[1])
            let ignoredTokens: Set<String> = [
                " • ", "•", " · ", "·", " ", "歌曲", "Song", "视频", "Video", "单曲", "Single", "EP"
            ]

            var plainCandidates: [String] = []
            for run in subtitleRuns {
                let rawText = (run["text"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                guard !rawText.isEmpty, !ignoredTokens.contains(rawText) else { continue }

                if let parsedDur = Self.parseDurationIfExact(rawText) {
                    duration = parsedDur
                    continue
                }

                let lower = rawText.lowercased()
                if lower.contains("plays") || lower.contains("views") || lower.contains("次播放") || lower.contains("次观看") {
                    continue
                }

                let pageType = extractBrowsePageType(from: run)
                if pageType == "MUSIC_PAGE_TYPE_ARTIST" {
                    artistParts.append(rawText)
                } else if pageType == "MUSIC_PAGE_TYPE_ALBUM" {
                    albumName = rawText
                } else {
                    plainCandidates.append(rawText)
                }
            }

            if artistParts.isEmpty, let firstPlain = plainCandidates.first {
                artistParts.append(firstPlain)
                if albumName == nil, plainCandidates.count > 1 {
                    albumName = plainCandidates[1]
                }
            } else if albumName == nil, let candidateAlbum = plainCandidates.first {
                albumName = candidateAlbum
            }
        }

        if duration == 0, let fixedColumns = renderer["fixedColumns"] as? [[String: Any]] {
            for col in fixedColumns {
                if let textDict = (col["musicResponsiveListItemFixedColumnRenderer"] as? [String: Any])?["text"] as? [String: Any],
                   let runs = textDict["runs"] as? [[String: Any]] {
                    for run in runs {
                        if let text = run["text"] as? String,
                           let parsed = Self.parseDurationIfExact(text.trimmingCharacters(in: .whitespacesAndNewlines)) {
                            duration = parsed
                            break
                        }
                    }
                }
            }
        }

        let artist = artistParts.isEmpty ? "YouTube Music" : artistParts.joined(separator: " / ")
        let rawCover = extractThumbnailURL(from: renderer) ?? ""
        let hdCover = Self.upgradeCoverURLTo1080(rawCover)

        return Track(
            videoId: videoId,
            title: title,
            artist: artist,
            album: albumName,
            coverURLString: hdCover,
            duration: duration,
            sourceID: id
        )
    }

    private func extractVideoId(from renderer: [String: Any]) -> String? {
        if let playlistData = renderer["playlistItemData"] as? [String: Any],
           let vid = playlistData["videoId"] as? String, !vid.isEmpty {
            return vid
        }
        if let overlay = renderer["overlay"] as? [String: Any],
           let thumbOverlay = overlay["musicItemThumbnailOverlayRenderer"] as? [String: Any],
           let content = thumbOverlay["content"] as? [String: Any],
           let playBtn = content["musicPlayButtonRenderer"] as? [String: Any],
           let nav = playBtn["playNavigationEndpoint"] as? [String: Any],
           let watch = nav["watchEndpoint"] as? [String: Any],
           let vid = watch["videoId"] as? String, !vid.isEmpty {
            return vid
        }
        if let flexColumns = renderer["flexColumns"] as? [[String: Any]],
           let first = flexColumns.first {
            let runs = extractRuns(fromFlexColumn: first)
            for run in runs {
                if let nav = run["navigationEndpoint"] as? [String: Any],
                   let watch = nav["watchEndpoint"] as? [String: Any],
                   let vid = watch["videoId"] as? String, !vid.isEmpty {
                    return vid
                }
            }
        }
        return nil
    }

    private func extractRuns(fromFlexColumn column: [String: Any]) -> [[String: Any]] {
        guard let inner = column["musicResponsiveListItemFlexColumnRenderer"] as? [String: Any],
              let text = inner["text"] as? [String: Any],
              let runs = text["runs"] as? [[String: Any]]
        else { return [] }
        return runs
    }

    private func extractBrowsePageType(from run: [String: Any]) -> String? {
        guard let nav = run["navigationEndpoint"] as? [String: Any],
              let browse = nav["browseEndpoint"] as? [String: Any],
              let configs = browse["browseEndpointContextSupportedConfigs"] as? [String: Any],
              let musicConfig = configs["browseEndpointContextMusicConfig"] as? [String: Any]
        else { return nil }
        return musicConfig["pageType"] as? String
    }

    private func extractThumbnailURL(from renderer: [String: Any]) -> String? {
        guard let thumb = renderer["thumbnail"] as? [String: Any],
              let musicThumb = thumb["musicThumbnailRenderer"] as? [String: Any],
              let innerThumb = musicThumb["thumbnail"] as? [String: Any],
              let thumbnails = innerThumb["thumbnails"] as? [[String: Any]],
              let best = thumbnails.last,
              let url = best["url"] as? String
        else { return nil }
        return url
    }

    static func upgradeCoverURLTo1080(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }

        if let range = trimmed.range(of: #"=w\d+-h\d+[^&\s]*"#, options: .regularExpression) {
            return trimmed.replacingCharacters(in: range, with: "=w1080-h1080-l90-rj")
        }
        if let range = trimmed.range(of: #"=s\d+[^&\s]*"#, options: .regularExpression) {
            return trimmed.replacingCharacters(in: range, with: "=w1080-h1080-l90-rj")
        }
        if trimmed.contains("googleusercontent.com") || trimmed.contains("ggpht.com") {
            return trimmed + "=w1080-h1080-l90-rj"
        }
        return trimmed
    }

    private static func parseDurationIfExact(_ text: String) -> TimeInterval? {
        let pattern = #"^\d{1,2}:\d{2}(?::\d{2})?$"#
        guard text.range(of: pattern, options: .regularExpression) != nil else { return nil }
        let parts = text.split(separator: ":").compactMap { Double($0) }
        switch parts.count {
        case 2: return parts[0] * 60 + parts[1]
        case 3: return parts[0] * 3600 + parts[1] * 60 + parts[2]
        default: return nil
        }
    }

    // MARK: - Lyrics Tree Search Helpers

    private func findLyricsBrowseID(in node: Any) -> String? {
        if let dict = node as? [String: Any] {
            if let browse = dict["browseEndpoint"] as? [String: Any],
               let browseId = browse["browseId"] as? String,
               browseId.hasPrefix("MPLY") {
                return browseId
            }
            for (_, value) in dict {
                if let found = findLyricsBrowseID(in: value) {
                    return found
                }
            }
        } else if let array = node as? [Any] {
            for element in array {
                if let found = findLyricsBrowseID(in: element) {
                    return found
                }
            }
        }
        return nil
    }

    private func findDescriptionShelfText(in node: Any) -> String? {
        if let dict = node as? [String: Any] {
            if let shelf = dict["musicDescriptionShelfRenderer"] as? [String: Any],
               let desc = shelf["description"] as? [String: Any],
               let runs = desc["runs"] as? [[String: Any]] {
                let text = runs.compactMap { $0["text"] as? String }.joined()
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if !text.isEmpty {
                    return text
                }
            }
            for (_, value) in dict {
                if let found = findDescriptionShelfText(in: value) {
                    return found
                }
            }
        } else if let array = node as? [Any] {
            for element in array {
                if let found = findDescriptionShelfText(in: element) {
                    return found
                }
            }
        }
        return nil
    }
}
