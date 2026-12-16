import Foundation

/// 国内多平台高音质免代理聚合音源引擎（FLAC 无损 / 320K MP3，国内直连）。
///
/// 聚合架构与自动故障转移（Fallback）链路：
/// 1. 主力源：酷我官方车载直连主节点（mobi.kuwo.cn）—— 原生无加密 FLAC 无损（2000kflac）+ 320K MP3 + 128K MP3
/// 2. 备用源 A：酷我官方车载备用节点（nmobi.kuwo.cn）—— 主节点超时/失败自动接管
/// 3. 备用源 B：网易云官方搜索 + Meting 320K 完整通道（api.qijieya.cn/meting，支持 302 跳转至 music.126.net 完整 320K MP3）
///
/// 所有候选音频流在交付 AVPlayer 前均经过轻量 Range: bytes=0-1023 探活：
/// - 校验 HTTP 200 / 206
/// - 校验真实音频 Content-Type（排除 HTML 报错页）
/// - 校验完整文件体积 > 800KB（过滤 30 秒试听片段）
/// - 校验 FLAC 文件头魔数为原生 "fLaC"（过滤加密 mflac 壳）
final class DomesticMusicAggregatorSource: AudioSourceProtocol, @unchecked Sendable {
    let id = "domestic_aggregator"
    let name = "国内高音质多源聚合（FLAC / 320K）"

    static let browserUserAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_3 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.3 Mobile/15E148 Safari/604.1"
    static let kuwoMediaUserAgent = "okhttp/3.10.0"

    private let session: URLSession

    init() {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 14
        config.timeoutIntervalForResource = 30
        self.session = URLSession(configuration: config)
    }

    // MARK: - Search

    func search(
        keyword: String,
        page: Int = 1,
        channel: SearchChannel = .aggregated
    ) async throws -> [Track] {
        let trimmed = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw AudioSourceError.emptyKeyword
        }

        switch channel {
        case .aggregated:
            // 主力：酷我标准 JSON 搜索（FLAC + 320K 覆盖最广）；失败则自动降级网易云搜索
            if let kuwoTracks = try? await searchKuwo(keyword: trimmed, page: page), !kuwoTracks.isEmpty {
                return kuwoTracks
            }
            return try await searchNetease(keyword: trimmed, page: page)
        case .netease:
            if let wyTracks = try? await searchNetease(keyword: trimmed, page: page), !wyTracks.isEmpty {
                return wyTracks
            }
            return try await searchKuwo(keyword: trimmed, page: page)
        }
    }

    // MARK: - Resolve Audio Stream (With Multi-Source Fallback & Probe)

    func resolveStream(
        for track: Track,
        preferredQuality: PreferredAudioQuality = .lossless
    ) async throws -> ResolvedAudioStream {
        var diagnostics: [String] = []
        var verifiedCandidates: [AudioStreamCandidate] = []
        var seenURLs = Set<String>()

        func tryAppendIfVerified(_ candidate: AudioStreamCandidate) async -> Bool {
            guard seenURLs.insert(candidate.url.absoluteString).inserted else { return false }
            let probe = await probeAudioCandidate(candidate)
            switch probe {
            case .success(let resolvedURL):
                let finalCandidate = AudioStreamCandidate(
                    url: resolvedURL,
                    headers: candidate.headers,
                    qualityLabel: candidate.qualityLabel,
                    shortQualityLabel: candidate.shortQualityLabel,
                    sourceName: candidate.sourceName,
                    bitrate: candidate.bitrate,
                    fileExtension: candidate.fileExtension,
                    contentType: candidate.contentType
                )
                verifiedCandidates.append(finalCandidate)
                return true
            case .failure(let reason):
                diagnostics.append("\(candidate.sourceName)[\(candidate.shortQualityLabel)]: \(reason)")
                return false
            }
        }

        // 1. 若歌曲本身来自酷我：按首选音质顺序尝试酷我主/备节点（FLAC -> 320K -> 128K），失败则跨平台兜底网易云
        if track.sourceID == "kuwo" {
            let kuwoCandidates = await fetchKuwoCandidates(rid: track.songId, preferredQuality: preferredQuality)
            for cand in kuwoCandidates {
                _ = await tryAppendIfVerified(cand)
                // 拿到首选音质及至少一个高音质备选即可快速起播（避免过多探活延迟）
                if verifiedCandidates.count >= 2 { break }
            }

            // 如果酷我未拿到任何可用完整流，自动跨平台匹配网易云 320K 兜底
            if verifiedCandidates.isEmpty {
                if let fallbackWY = await findMatchingNeteaseTrack(title: track.title, artist: track.artist),
                   let wyCandidate = makeNeteaseQijieyaCandidate(songId: fallbackWY.songId) {
                    _ = await tryAppendIfVerified(wyCandidate)
                }
            }
        } else if track.sourceID == "netease" {
            // 2. 若歌曲来自网易云：先按首选音质匹配酷我无损 FLAC（当选无损时），再走网易云 320K 完整通道，最后兜底酷我 320K
            if preferredQuality == .lossless,
               let matchedKuwo = await findMatchingKuwoTrack(title: track.title, artist: track.artist) {
                let kuwoFLACs = await fetchKuwoCandidates(rid: matchedKuwo.songId, preferredQuality: .lossless)
                    .filter { $0.fileExtension == "flac" }
                for flacCand in kuwoFLACs {
                    if await tryAppendIfVerified(flacCand) { break }
                }
            }

            if let wyCandidate = makeNeteaseQijieyaCandidate(songId: track.songId) {
                _ = await tryAppendIfVerified(wyCandidate)
            }

            // 网易云直链失败时跨平台自动匹配酷我 320K/128K
            if verifiedCandidates.isEmpty,
               let matchedKuwo = await findMatchingKuwoTrack(title: track.title, artist: track.artist) {
                let kuwoFallbacks = await fetchKuwoCandidates(rid: matchedKuwo.songId, preferredQuality: preferredQuality)
                for cand in kuwoFallbacks {
                    if await tryAppendIfVerified(cand) { break }
                }
            }
        } else {
            // 兼容其它 sourceID：按歌名歌手跨平台聚合解析
            if let matchedKuwo = await findMatchingKuwoTrack(title: track.title, artist: track.artist) {
                let kuwoCands = await fetchKuwoCandidates(rid: matchedKuwo.songId, preferredQuality: preferredQuality)
                for cand in kuwoCands {
                    if await tryAppendIfVerified(cand) { break }
                }
            }
            if verifiedCandidates.isEmpty,
               let matchedWY = await findMatchingNeteaseTrack(title: track.title, artist: track.artist),
               let wyCandidate = makeNeteaseQijieyaCandidate(songId: matchedWY.songId) {
                _ = await tryAppendIfVerified(wyCandidate)
            }
        }

        guard let best = verifiedCandidates.first else {
            let reason = diagnostics.prefix(3).joined(separator: "；")
            if reason.isEmpty {
                throw AudioSourceError.streamNotFound
            }
            throw AudioSourceError.apiError(reason)
        }

        return ResolvedAudioStream(
            url: best.url,
            headers: best.headers,
            qualityLabel: best.qualityLabel,
            shortQualityLabel: best.shortQualityLabel,
            candidates: verifiedCandidates
        )
    }

    // MARK: - Native Synchronized Lyrics (Kuwo + Netease)

    func fetchKuwoLyrics(rid: String) async -> [LyricLine] {
        guard let url = URL(string: "https://m.kuwo.cn/newh5/singles/songinfoandlrc?musicId=\(rid)&httpsStatus=1") else {
            return []
        }
        var request = URLRequest(url: url)
        request.setValue(Self.browserUserAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("https://m.kuwo.cn/", forHTTPHeaderField: "Referer")

        guard let (data, response) = try? await session.data(for: request),
              let http = response as? HTTPURLResponse,
              (200...299).contains(http.statusCode),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let dataDict = root["data"] as? [String: Any],
              let list = dataDict["lrclist"] as? [[String: Any]],
              !list.isEmpty
        else { return [] }

        var result: [LyricLine] = []
        for item in list {
            let text = (item["lineLyric"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }
            let timeVal: TimeInterval? = {
                if let tStr = item["time"] as? String { return Double(tStr) }
                if let tNum = item["time"] as? Double { return tNum }
                return nil
            }()
            if let timeVal {
                result.append(LyricLine(time: timeVal, text: text))
            }
        }
        return result.sorted { $0.time < $1.time }
    }

    func fetchNeteaseLyrics(songId: String) async -> [LyricLine] {
        guard let url = URL(string: "https://music.163.com/api/song/lyric?id=\(songId)&lv=1&kv=1&tv=-1") else {
            return []
        }
        var request = URLRequest(url: url)
        request.setValue(Self.browserUserAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("https://music.163.com/", forHTTPHeaderField: "Referer")

        guard let (data, response) = try? await session.data(for: request),
              let http = response as? HTTPURLResponse,
              (200...299).contains(http.statusCode),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let lrcDict = root["lrc"] as? [String: Any],
              let rawLRC = lrcDict["lyric"] as? String,
              !rawLRC.isEmpty
        else { return [] }

        return LRCParser.parse(rawLRC)
    }

    func findMatchingNeteaseTrack(title: String, artist: String) async -> Track? {
        let query = "\(title) \(artist)".trimmingCharacters(in: .whitespacesAndNewlines)
        guard let list = try? await searchNetease(keyword: query, page: 1), !list.isEmpty else {
            return nil
        }
        return list.first {
            $0.title.localizedCaseInsensitiveContains(title) || title.localizedCaseInsensitiveContains($0.title)
        } ?? list.first
    }

    func findMatchingKuwoTrack(title: String, artist: String) async -> Track? {
        let query = "\(title) \(artist)".trimmingCharacters(in: .whitespacesAndNewlines)
        guard let list = try? await searchKuwo(keyword: query, page: 1), !list.isEmpty else {
            return nil
        }
        return list.first {
            $0.title.localizedCaseInsensitiveContains(title) || title.localizedCaseInsensitiveContains($0.title)
        } ?? list.first
    }

    // MARK: - Provider 1 & 2: Kuwo Official Direct (mobi.kuwo.cn + nmobi.kuwo.cn)

    private func searchKuwo(keyword: String, page: Int) async throws -> [Track] {
        let pn = max(0, page - 1)
        var components = URLComponents(string: "http://search.kuwo.cn/r.s")
        components?.queryItems = [
            URLQueryItem(name: "client", value: "kt"),
            URLQueryItem(name: "all", value: keyword),
            URLQueryItem(name: "pn", value: String(pn)),
            URLQueryItem(name: "rn", value: "20"),
            URLQueryItem(name: "uid", value: "794762570"),
            URLQueryItem(name: "ver", value: "kwplayer_ar_9.2.2.1"),
            URLQueryItem(name: "vipver", value: "1"),
            URLQueryItem(name: "show_copyright_off", value: "1"),
            URLQueryItem(name: "newver", value: "1"),
            URLQueryItem(name: "ft", value: "music"),
            URLQueryItem(name: "cluster", value: "0"),
            URLQueryItem(name: "strategy", value: "2012"),
            URLQueryItem(name: "encoding", value: "utf8"),
            URLQueryItem(name: "rformat", value: "json"),
            URLQueryItem(name: "vermerge", value: "1"),
            URLQueryItem(name: "mobi", value: "1"),
            URLQueryItem(name: "issubtitle", value: "1")
        ]
        guard let url = components?.url else { throw AudioSourceError.invalidURL }

        var request = URLRequest(url: url)
        request.setValue(Self.browserUserAgent, forHTTPHeaderField: "User-Agent")

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw AudioSourceError.invalidResponse
        }
        guard (200...299).contains(http.statusCode) else {
            throw AudioSourceError.httpError(http.statusCode)
        }

        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let abslist = root["abslist"] as? [[String: Any]]
        else { return [] }

        var tracks: [Track] = []
        var seenIDs = Set<String>()

        for item in abslist {
            let rawRid = (item["DC_TARGETID"] as? String)
                ?? (item["MUSICRID"] as? String)?.replacingOccurrences(of: "MUSIC_", with: "")
                ?? ""
            guard !rawRid.isEmpty, seenIDs.insert(rawRid).inserted else { continue }

            let title = Self.decodeHTML((item["NAME"] as? String) ?? (item["SONGNAME"] as? String) ?? "")
            guard !title.isEmpty else { continue }

            let artist = Self.decodeHTML((item["ARTIST"] as? String) ?? "未知歌手")
            let albumRaw = Self.decodeHTML((item["ALBUM"] as? String) ?? "")
            let album = albumRaw.isEmpty ? nil : albumRaw

            let duration: TimeInterval = {
                if let dStr = item["DURATION"] as? String, let d = Double(dStr) { return d }
                if let dNum = item["DURATION"] as? Double { return dNum }
                return 0
            }()

            let coverURL = Self.buildKuwoCoverURL(
                albumPicShort: item["web_albumpic_short"] as? String,
                artistPicShort: item["web_artistpic_short"] as? String,
                mvPic: item["hts_MVPIC"] as? String
            )

            // 预标记是否含无损标签（仅作副标题提示，实际以播放时探活为准）
            let minfo = (item["MINFO"] as? String ?? "").lowercased()
            let qualityHint = minfo.contains("format:flac") ? "FLAC" : "320K"

            tracks.append(
                Track(
                    songId: rawRid,
                    title: title,
                    artist: artist,
                    album: album,
                    coverURLString: coverURL,
                    duration: duration,
                    sourceID: "kuwo",
                    qualityLabel: qualityHint
                )
            )
        }
        return tracks
    }

    private func fetchKuwoCandidates(
        rid: String,
        preferredQuality: PreferredAudioQuality
    ) async -> [AudioStreamCandidate] {
        // 按用户首选音质生成请求优先级序列
        let brOrder: [String]
        switch preferredQuality {
        case .lossless:
            brOrder = ["2000kflac", "320kmp3", "128kmp3"]
        case .high320:
            brOrder = ["320kmp3", "128kmp3", "2000kflac"]
        case .standard:
            brOrder = ["128kmp3", "320kmp3"]
        }

        let hosts: [(host: String, name: String)] = [
            ("https://mobi.kuwo.cn/mobi.s", "酷我直连"),
            ("http://nmobi.kuwo.cn/mobi.s", "酷我备用")
        ]

        var results: [AudioStreamCandidate] = []
        var seenKey = Set<String>()

        for br in brOrder {
            var gotForThisTier = false
            for entry in hosts {
                if let candidate = await requestKuwoMobileURL(
                    endpoint: entry.host,
                    sourceName: entry.name,
                    rid: rid,
                    requestedBr: br
                ) {
                    let dedupKey = "\(candidate.fileExtension)_\(candidate.bitrate)"
                    if seenKey.insert(dedupKey).inserted {
                        results.append(candidate)
                    }
                    gotForThisTier = true
                    break
                }
            }
            _ = gotForThisTier
        }
        return results
    }

    private func requestKuwoMobileURL(
        endpoint: String,
        sourceName: String,
        rid: String,
        requestedBr: String
    ) async -> AudioStreamCandidate? {
        let ts = Int64(Date().timeIntervalSince1970 * 1000)
        let randSuffix = Int.random(in: 100_000...999_999)
        let user = "C_APK_guanwang_\(ts)\(randSuffix)"

        var components = URLComponents(string: endpoint)
        components?.queryItems = [
            URLQueryItem(name: "f", value: "web"),
            URLQueryItem(name: "source", value: "kwplayercar_ar_6.0.0.9_B_jiakong_vh.apk"),
            URLQueryItem(name: "from", value: "PC"),
            URLQueryItem(name: "type", value: "convert_url_with_sign"),
            URLQueryItem(name: "br", value: requestedBr),
            URLQueryItem(name: "rid", value: rid),
            URLQueryItem(name: "user", value: user)
        ]
        guard let url = components?.url else { return nil }

        var request = URLRequest(url: url)
        request.setValue(Self.kuwoMediaUserAgent, forHTTPHeaderField: "User-Agent")

        guard let (data, response) = try? await session.data(for: request),
              let http = response as? HTTPURLResponse,
              (200...299).contains(http.statusCode),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let dataDict = root["data"] as? [String: Any],
              let urlStr = dataDict["url"] as? String,
              !urlStr.isEmpty,
              let streamURL = URL(string: urlStr)
        else { return nil }

        // 严禁接受加密格式（如 mgg / mflac，含非空 ekey）
        if let ekey = dataDict["ekey"] as? String, !ekey.isEmpty {
            return nil
        }

        let format = (dataDict["format"] as? String ?? "").lowercased()
        let encryptedExts: Set<String> = ["mgg", "mflac", "mggl", "mogg", "mmp4", "mgg9", "mflac9", "mgg1", "mflac1"]
        guard !encryptedExts.contains(format) else { return nil }

        let bitrate: Int = {
            if let bInt = dataDict["bitrate"] as? Int { return bInt }
            if let bStr = dataDict["bitrate"] as? String, let b = Int(bStr) { return b }
            return 0
        }()

        // 过滤静默降级到的 48K aac
        if bitrate > 0 && bitrate < 96 {
            return nil
        }

        // 若请求的是 FLAC 但服务端降级返回非 flac 或低码率，不标为 FLAC
        let ext: String
        let contentType: String
        let label: String
        let shortLabel: String

        if format == "flac" || urlStr.lowercased().contains(".flac") {
            ext = "flac"
            contentType = "audio/flac"
            label = "FLAC 无损"
            shortLabel = "FLAC"
        } else if format == "mp3" || urlStr.lowercased().contains(".mp3") {
            ext = "mp3"
            contentType = "audio/mpeg"
            if bitrate >= 256 {
                label = "320K MP3"
                shortLabel = "320K"
            } else if bitrate >= 160 {
                label = "192K MP3"
                shortLabel = "192K"
            } else {
                label = "128K MP3"
                shortLabel = "128K"
            }
        } else if format == "m4a" || format == "aac" {
            ext = "m4a"
            contentType = "audio/mp4"
            label = "\(max(128, bitrate))K AAC"
            shortLabel = "\(max(128, bitrate))K"
        } else {
            return nil
        }

        let headers = [
            "User-Agent": Self.kuwoMediaUserAgent,
            "Referer": "https://www.kuwo.cn/"
        ]

        return AudioStreamCandidate(
            url: streamURL,
            headers: headers,
            qualityLabel: label,
            shortQualityLabel: shortLabel,
            sourceName: sourceName,
            bitrate: bitrate > 0 ? bitrate : (ext == "flac" ? 1000 : 320),
            fileExtension: ext,
            contentType: contentType
        )
    }

    // MARK: - Provider 3: Netease Official Search + Qijieya Meting 320K

    private func searchNetease(keyword: String, page: Int) async throws -> [Track] {
        let offset = max(0, page - 1) * 20
        var components = URLComponents(string: "https://music.163.com/api/cloudsearch/pc")
        components?.queryItems = [
            URLQueryItem(name: "s", value: keyword),
            URLQueryItem(name: "type", value: "1"),
            URLQueryItem(name: "limit", value: "20"),
            URLQueryItem(name: "offset", value: String(offset))
        ]
        guard let url = components?.url else { throw AudioSourceError.invalidURL }

        var request = URLRequest(url: url)
        request.setValue(Self.browserUserAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("https://music.163.com/", forHTTPHeaderField: "Referer")

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw AudioSourceError.invalidResponse
        }
        guard (200...299).contains(http.statusCode) else {
            throw AudioSourceError.httpError(http.statusCode)
        }

        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let result = root["result"] as? [String: Any],
              let songs = result["songs"] as? [[String: Any]]
        else { return [] }

        var tracks: [Track] = []
        for song in songs {
            guard let idInt = song["id"] as? Int,
                  let name = song["name"] as? String,
                  !name.isEmpty
            else { continue }

            let artists: String = {
                if let arList = song["ar"] as? [[String: Any]] {
                    let names = arList.compactMap { $0["name"] as? String }.filter { !$0.isEmpty }
                    if !names.isEmpty { return names.joined(separator: " / ") }
                }
                return "未知歌手"
            }()

            let alDict = song["al"] as? [String: Any]
            let album = alDict?["name"] as? String
            var cover = (alDict?["picUrl"] as? String) ?? ""
            if cover.hasPrefix("http://") {
                cover = "https://" + cover.dropFirst(7)
            }
            if !cover.isEmpty && !cover.contains("?param=") {
                cover += "?param=800y800"
            }

            let durationMs = (song["dt"] as? Double) ?? 0
            tracks.append(
                Track(
                    songId: String(idInt),
                    title: name,
                    artist: artists,
                    album: album,
                    coverURLString: cover,
                    duration: durationMs / 1000.0,
                    sourceID: "netease",
                    qualityLabel: "320K"
                )
            )
        }
        return tracks
    }

    private func makeNeteaseQijieyaCandidate(songId: String) -> AudioStreamCandidate? {
        guard let url = URL(string: "https://api.qijieya.cn/meting/?server=netease&type=url&id=\(songId)") else {
            return nil
        }
        return AudioStreamCandidate(
            url: url,
            headers: [
                "User-Agent": Self.browserUserAgent,
                "Referer": "https://music.163.com/"
            ],
            qualityLabel: "320K MP3",
            shortQualityLabel: "320K",
            sourceName: "网易云 320K",
            bitrate: 320,
            fileExtension: "mp3",
            contentType: "audio/mpeg"
        )
    }

    // MARK: - Live Range Probe (HTTP 200/206 + Real Audio + Size > 800KB + Magic Bytes)

    private enum ProbeResult {
        case success(resolvedURL: URL)
        case failure(String)
    }

    private func probeAudioCandidate(_ candidate: AudioStreamCandidate) async -> ProbeResult {
        var request = URLRequest(url: candidate.url)
        request.httpMethod = "GET"
        request.timeoutInterval = 10
        request.cachePolicy = .reloadIgnoringLocalCacheData
        for (key, value) in candidate.headers {
            request.setValue(value, forHTTPHeaderField: key)
        }
        request.setValue("bytes=0-1023", forHTTPHeaderField: "Range")

        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                return .failure("非 HTTP 响应")
            }

            if http.statusCode == 403 {
                return .failure("HTTP 403 被拦截")
            }
            guard http.statusCode == 200 || http.statusCode == 206 else {
                return .failure("HTTP \(http.statusCode)")
            }

            let contentType = (http.value(forHTTPHeaderField: "Content-Type") ?? "").lowercased()
            if contentType.contains("text/html") || contentType.contains("application/json") || contentType.contains("text/plain") {
                return .failure("返回非音频内容(\(contentType))")
            }

            guard data.count >= 4 else {
                return .failure("返回数据为空")
            }

            // 校验完整文件体积：过滤 30 秒试听片段（通常 < 500KB）
            if let totalBytes = Self.extractTotalBytes(from: http), totalBytes < 800_000 {
                return .failure("疑似试听片段(\(totalBytes / 1024)KB)")
            }

            // 校验 FLAC 原生头魔数 "fLaC"，拦截加密壳
            if candidate.fileExtension == "flac" {
                let magic = String(data: data.prefix(4), encoding: .ascii)
                if magic != "fLaC" {
                    return .failure("非标准原生 FLAC 头(\(magic ?? "unknown"))")
                }
            }

            let finalURL = http.url ?? candidate.url
            return .success(resolvedURL: finalURL)
        } catch let urlError as URLError {
            return .failure("网络异常(\(urlError.code.rawValue))")
        } catch {
            return .failure(error.localizedDescription)
        }
    }

    private static func extractTotalBytes(from http: HTTPURLResponse) -> Int64? {
        if let range = http.value(forHTTPHeaderField: "Content-Range"),
           let slash = range.lastIndex(of: "/") {
            let totalStr = String(range[range.index(after: slash)...]).trimmingCharacters(in: .whitespaces)
            if let total = Int64(totalStr), total > 0 {
                return total
            }
        }
        if let lengthStr = http.value(forHTTPHeaderField: "Content-Length"),
           let len = Int64(lengthStr),
           http.statusCode == 200 {
            return len
        }
        return nil
    }

    private static func buildKuwoCoverURL(
        albumPicShort: String?,
        artistPicShort: String?,
        mvPic: String?
    ) -> String {
        if let rawAlbum = albumPicShort, !rawAlbum.isEmpty {
            if rawAlbum.hasPrefix("http") {
                return rawAlbum.replacingOccurrences(of: "http://", with: "https://")
            }
            let hdPath = rawAlbum.replacingOccurrences(of: #"^\d+/"#, with: "500/", options: .regularExpression)
            return "https://img4.kuwo.cn/star/albumcover/\(hdPath)"
        }
        if let rawArtist = artistPicShort, !rawArtist.isEmpty {
            let hdPath = rawArtist.replacingOccurrences(of: #"^\d+/"#, with: "500/", options: .regularExpression)
            return "https://img1.kuwo.cn/star/starheads/\(hdPath)"
        }
        if let mv = mvPic, mv.hasPrefix("http") {
            return mv.replacingOccurrences(of: "http://", with: "https://")
        }
        return ""
    }

    private static func decodeHTML(_ raw: String) -> String {
        var text = raw
        let map: [(String, String)] = [
            ("&nbsp;", " "),
            ("&amp;", "&"),
            ("&quot;", "\""),
            ("&#39;", "'"),
            ("&apos;", "'"),
            ("&lt;", "<"),
            ("&gt;", ">")
        ]
        for (entity, rep) in map {
            text = text.replacingOccurrences(of: entity, with: rep)
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
