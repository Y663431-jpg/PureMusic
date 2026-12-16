import Foundation

struct LyricsFetchResult: Sendable {
    let syncedLines: [LyricLine]
    let plainLyrics: String?
    let matchedTitle: String?
}

actor LyricsService {
    static let shared = LyricsService()

    private let session: URLSession
    private var cache: [String: LyricsFetchResult] = [:]

    private init() {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 12
        self.session = URLSession(configuration: config)
    }

    func fetchLyrics(for track: Track) async -> LyricsFetchResult {
        if let cached = cache[track.id] {
            return cached
        }

        let (cleanTitle, guessedArtist) = Self.extractSongMetadata(
            rawTitle: track.title,
            fallbackArtist: track.artist
        )

        var candidates: [LRCLibItem] = []

        // 1. 优先尝试带曲名与歌手的组合搜索
        if !cleanTitle.isEmpty {
            if let exact = try? await queryLRCLib(trackName: cleanTitle, artistName: guessedArtist), !exact.isEmpty {
                candidates = exact
            }
        }

        // 2. 若未命中，则用清洗后的关键词做通用搜索
        if candidates.isEmpty, !cleanTitle.isEmpty {
            if let fallback = try? await queryLRCLib(query: cleanTitle), !fallback.isEmpty {
                candidates = fallback
            }
        }

        // 3. 仍未命中则使用原始标题关键词兜底
        if candidates.isEmpty {
            let rawQuery = track.title.trimmingCharacters(in: .whitespacesAndNewlines)
            if !rawQuery.isEmpty, let lastTry = try? await queryLRCLib(query: rawQuery) {
                candidates = lastTry
            }
        }

        let result = Self.pickBestResult(from: candidates, targetDuration: track.duration)
        cache[track.id] = result
        return result
    }

    // MARK: - Private

    private struct LRCLibItem: Decodable {
        let trackName: String?
        let artistName: String?
        let duration: Double?
        let syncedLyrics: String?
        let plainLyrics: String?
    }

    private func queryLRCLib(trackName: String, artistName: String?) async throws -> [LRCLibItem] {
        var components = URLComponents(string: "https://lrclib.net/api/search")
        var items = [URLQueryItem(name: "track_name", value: trackName)]
        if let artist = artistName, !artist.isEmpty {
            items.append(URLQueryItem(name: "artist_name", value: artist))
        }
        components?.queryItems = items
        guard let url = components?.url else { return [] }
        return try await performRequest(url: url)
    }

    private func queryLRCLib(query: String) async throws -> [LRCLibItem] {
        var components = URLComponents(string: "https://lrclib.net/api/search")
        components?.queryItems = [URLQueryItem(name: "q", value: query)]
        guard let url = components?.url else { return [] }
        return try await performRequest(url: url)
    }

    private func performRequest(url: URL) async throws -> [LRCLibItem] {
        var request = URLRequest(url: url)
        request.setValue("PureMusic/1.0 (iOS)", forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            return []
        }
        return (try? JSONDecoder().decode([LRCLibItem].self, from: data)) ?? []
    }

    private static func pickBestResult(from items: [LRCLibItem], targetDuration: TimeInterval) -> LyricsFetchResult {
        guard !items.isEmpty else {
            return LyricsFetchResult(syncedLines: [], plainLyrics: nil, matchedTitle: nil)
        }

        let syncedItems = items.filter {
            guard let synced = $0.syncedLyrics else { return false }
            return !synced.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }

        let pool = syncedItems.isEmpty ? items : syncedItems
        let best = pool.min { lhs, rhs in
            let lDiff = abs((lhs.duration ?? targetDuration) - targetDuration)
            let rDiff = abs((rhs.duration ?? targetDuration) - targetDuration)
            return lDiff < rDiff
        } ?? pool[0]

        let parsedLines = best.syncedLyrics.map { LRCParser.parse($0) } ?? []
        return LyricsFetchResult(
            syncedLines: parsedLines,
            plainLyrics: best.plainLyrics?.trimmingCharacters(in: .whitespacesAndNewlines),
            matchedTitle: best.trackName
        )
    }

    /// 清洗 B 站视频标题中的标签与噪音，尽可能提取干净的歌曲名与歌手名
    private static func extractSongMetadata(rawTitle: String, fallbackArtist: String) -> (String, String?) {
        var text = rawTitle

        // 优先提取书名号 《歌名》
        if let range = text.range(of: #"《([^》]+)》"#, options: .regularExpression) {
            let inside = String(text[range]).replacingOccurrences(of: "《", with: "").replacingOccurrences(of: "》", with: "")
            let cleanedInside = inside.trimmingCharacters(in: .whitespacesAndNewlines)
            if !cleanedInside.isEmpty {
                return (cleanedInside, nil)
            }
        }

        // 移除各种括号里的标签：【...】 [...] (...) （...）
        let bracketPatterns = [
            #"【[^】]*】"#,
            #"\[[^\]]*\]"#,
            #"（[^）]*）"#,
            #"\([^\)]*\)"#
        ]
        for pattern in bracketPatterns {
            text = text.replacingOccurrences(of: pattern, with: " ", options: .regularExpression)
        }

        // 移除常见视频后缀词
        let noiseWords = [
            "4K", "8K", "HDR", "Hi-Res", "HIRES", "FLAC", "MV", "Official Video",
            "Official MV", "Lyrics", "Lyric Video", "Live", "无损", "高音质",
            "完整版", "纯享版", "纯享", "现场版", "官方", "超清", "高清", "歌词版"
        ]
        for word in noiseWords {
            text = text.replacingOccurrences(of: word, with: " ", options: .caseInsensitive)
        }

        text = text.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)

        // 尝试解析 "歌手 - 歌名" 格式
        for separator in [" - ", "—", "–", " | "] {
            let parts = text.components(separatedBy: separator)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            if parts.count == 2 {
                return (parts[1], parts[0])
            }
        }

        // B站 UP 主多为搬运号而非原唱，未拆出明确歌手时仅传清洗后的歌名以提高命中率
        _ = fallbackArtist
        return (text, nil)
    }
}
