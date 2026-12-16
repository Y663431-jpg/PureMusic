import Foundation

/// 直连 YouTube Music 官方 InnerTube 接口的纯音轨音源。
/// - 搜索：WEB_REMIX（hl=zh-CN, gl=US），默认携带官方 Songs 过滤参数，优先返回官方纯音频与 1080x1080 高清专辑封面。
/// - 播放解析：优先使用 IOS 客户端上下文，未拿到有效 audio/mp4 直链时自动回退 ANDROID_VR，
///   严格筛选 iOS AVPlayer 原生支持的 audio/mp4（itag 141 256K > itag 140 128K 母带 > 其余最高码率 audio/mp4），
///   绝不选择 audio/webm / opus，并保留 IOS 原生 hlsManifestUrl 作为最终兜底。
final class YouTubeMusicSource: AudioSourceProtocol, @unchecked Sendable {
    let id = "ytmusic"
    let name = "YouTube Music 官方纯音轨"

    private let session: URLSession

    // MARK: - InnerTube Client Constants

    static let webUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36"
    static let iosUserAgent = "com.google.ios.youtube/20.10.4 (iPhone16,2; U; CPU iOS 18_3_2 like Mac OS X;)"
    static let androidVRUserAgent = "com.google.android.apps.youtube.vr.oculus/1.60.19 (Linux; U; Android 12L; eureka-user Build/SQ3A.220605.009.A1) gzip"

    private static let webRemixClientVersion = "1.20250101.01.00"
    private static let iosClientVersion = "20.10.4"
    private static let androidVRClientVersion = "1.60.19"

    /// 官方「歌曲（Songs）」过滤参数
    private static let songsFilterParamsEncoded = "EgWKAQIIAWoKEAMQBBAJEAoQBQ%3D%3D"
    private static let songsFilterParamsRaw = "EgWKAQIIAWoKEAMQBBAJEAoQBQ=="

    init() {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 18
        config.timeoutIntervalForResource = 35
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

        // 第一页直接按官方 Songs 参数检索；若 url-encoded params 未命中则自动用 raw params 重试一次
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

        // 综合模式或 Songs 兜底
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

    // MARK: - Resolve Audio Stream (IOS -> ANDROID_VR -> HLS Fallback)

    func resolveStream(for track: Track) async throws -> ResolvedAudioStream {
        var allCandidates: [AudioStreamCandidate] = []
        var hlsFallbackCandidate: AudioStreamCandidate?
        var lastReason: String?

        // 1. 优先使用 IOS 客户端上下文
        do {
            let iosResult = try await fetchPlayerResponse(videoId: track.videoId, client: .ios)
            allCandidates.append(contentsOf: iosResult.mp4Candidates)
            if let hls = iosResult.hlsCandidate {
                hlsFallbackCandidate = hls
            }
            if let reason = iosResult.unplayableReason {
                lastReason = reason
            }
        } catch {
            lastReason = error.localizedDescription
        }

        // 2. 若 IOS 未拿到有效 audio/mp4 直链（或无 141/140 直链），自动回退 ANDROID_VR 客户端获取无签名加密直链
        let hasDirectMP4 = !allCandidates.isEmpty
        if !hasDirectMP4 {
            do {
                let vrResult = try await fetchPlayerResponse(videoId: track.videoId, client: .androidVR)
                allCandidates.append(contentsOf: vrResult.mp4Candidates)
                if hlsFallbackCandidate == nil, let hls = vrResult.hlsCandidate {
                    hlsFallbackCandidate = hls
                }
                if let reason = vrResult.unplayableReason {
                    lastReason = reason
                }
            } catch {
                lastReason = error.localizedDescription
            }
        }

        // 3. 按严格音质优先级排序所有 audio/mp4 直链（141 256K > 140 128K 母带 > bitrate 降序）
        allCandidates.sort { lhs, rhs in
            let lRank = Self.itagPriority(lhs.itag)
            let rRank = Self.itagPriority(rhs.itag)
            if lRank != rRank { return lRank > rRank }
            return lhs.bitrate > rhs.bitrate
        }

        // 4. 去重同 itag/url，并将 IOS 原生 HLS 作为末尾自动兜底（若直链 403/失败会自动切换）
        var deduped: [AudioStreamCandidate] = []
        var seenURLs = Set<String>()
        for item in allCandidates {
            if seenURLs.insert(item.url.absoluteString).inserted {
                deduped.append(item)
            }
        }
        if let hls = hlsFallbackCandidate, seenURLs.insert(hls.url.absoluteString).inserted {
            deduped.append(hls)
        }

        guard let best = deduped.first else {
            if let lastReason, !lastReason.isEmpty {
                throw AudioSourceError.apiError(lastReason)
            }
            throw AudioSourceError.streamNotFound
        }

        return ResolvedAudioStream(
            url: best.url,
            headers: best.headers,
            qualityLabel: best.qualityLabel,
            shortQualityLabel: best.shortQualityLabel,
            candidates: deduped
        )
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
        case ios
        case androidVR

        var userAgent: String {
            switch self {
            case .ios: return YouTubeMusicSource.iosUserAgent
            case .androidVR: return YouTubeMusicSource.androidVRUserAgent
            }
        }

        var clientNameHeader: String {
            switch self {
            case .ios: return "5"
            case .androidVR: return "28"
            }
        }

        var clientVersion: String {
            switch self {
            case .ios: return YouTubeMusicSource.iosClientVersion
            case .androidVR: return YouTubeMusicSource.androidVRClientVersion
            }
        }

        var clientContext: [String: Any] {
            switch self {
            case .ios:
                return [
                    "clientName": "IOS",
                    "clientVersion": YouTubeMusicSource.iosClientVersion,
                    "deviceMake": "Apple",
                    "deviceModel": "iPhone16,2",
                    "osName": "iPhone",
                    "osVersion": "18.3.2.22D82",
                    "hl": "zh-CN",
                    "gl": "US"
                ]
            case .androidVR:
                return [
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
            "context": [
                "client": client.clientContext
            ],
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
        var mp4Candidates: [AudioStreamCandidate] = []
        var hlsCandidate: AudioStreamCandidate?

        if let streamingData = root["streamingData"] as? [String: Any] {
            // 1. 解析 adaptiveFormats 中的 audio/mp4 高码率轨（严格排除 webm / opus）
            if let adaptiveFormats = streamingData["adaptiveFormats"] as? [[String: Any]] {
                for fmt in adaptiveFormats {
                    guard let urlString = fmt["url"] as? String,
                          !urlString.isEmpty,
                          let streamURL = URL(string: urlString),
                          let mimeType = fmt["mimeType"] as? String
                    else { continue }

                    let lowerMime = mimeType.lowercased()
                    // 严禁 webm 或 opus（iOS AVPlayer 原生不支持）
                    guard lowerMime.contains("audio/mp4"),
                          !lowerMime.contains("webm"),
                          !lowerMime.contains("opus")
                    else { continue }

                    let itag = fmt["itag"] as? Int ?? 0
                    let bitrate = (fmt["averageBitrate"] as? Int) ?? (fmt["bitrate"] as? Int) ?? 0
                    let (label, shortLabel) = Self.qualityLabels(forItag: itag, bitrate: bitrate)

                    mp4Candidates.append(
                        AudioStreamCandidate(
                            url: streamURL,
                            headers: headers,
                            qualityLabel: label,
                            shortQualityLabel: shortLabel,
                            bitrate: bitrate,
                            itag: itag,
                            isHLS: false
                        )
                    )
                }
            }

            // 2. 提取原生 HLS Manifest 作为兜底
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

        let unplayable = (status != "OK" && mp4Candidates.isEmpty && hlsCandidate == nil) ? reason : nil
        return PlayerFetchResult(
            mp4Candidates: mp4Candidates,
            hlsCandidate: hlsCandidate,
            unplayableReason: unplayable
        )
    }

    private static func itagPriority(_ itag: Int) -> Int {
        switch itag {
        case 141: return 300 // 256K AAC
        case 140: return 200 // 128K M4A 官方母带
        case 139: return 50  // 48K 低码率 M4A
        default: return 100  // 其他 audio/mp4 轨按 bitrate 排
        }
    }

    private static func qualityLabels(forItag itag: Int, bitrate: Int) -> (String, String) {
        switch itag {
        case 141:
            return ("256K AAC", "256K")
        case 140:
            return ("128K M4A 母带", "128K")
        default:
            let kbps = max(64, Int((Double(bitrate) / 1000.0).rounded()))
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

                // 跳过播放次数文案（如 "123万次播放" / "5M plays"）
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

        // 若副标题未含时长，尝试从 fixedColumns 提取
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

    /// 将封面尺寸参数（如 =w60-h60、=w120-h120-l90-rj）统一升级为 =w1080-h1080-l90-rj 获取高清 1:1 专辑图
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
