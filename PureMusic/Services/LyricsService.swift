import Foundation

struct LyricsFetchResult: Sendable {
    let syncedLines: [LyricLine]
    let plainLyrics: String?
    let sourceLabel: String?
}

actor LyricsService {
    static let shared = LyricsService()

    private let session: URLSession
    private let ytFallbackSource = YouTubeMusicSource()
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

        let cleanTitle = Self.cleanTitle(track.title)
        let primaryArtist = Self.primaryArtist(track.artist)

        var candidates: [LRCLibItem] = []

        // 1. 优先用歌名 + 歌手精准搜索 LRCLIB
        if !cleanTitle.isEmpty {
            if let exact = try? await queryLRCLib(trackName: cleanTitle, artistName: primaryArtist), !exact.isEmpty {
                candidates = exact
            }
        }

        // 2. 其次用「歌名 歌手」组合关键词搜索
        if candidates.isEmpty, !cleanTitle.isEmpty {
            let combined = [cleanTitle, primaryArtist].compactMap { $0 }.joined(separator: " ")
            if !combined.isEmpty, let combinedRes = try? await queryLRCLib(query: combined), !combinedRes.isEmpty {
                candidates = combinedRes
            }
        }

        // 3. 再次用纯歌名搜索
        if candidates.isEmpty, !cleanTitle.isEmpty {
            if let titleOnly = try? await queryLRCLib(query: cleanTitle), !titleOnly.isEmpty {
                candidates = titleOnly
            }
        }

        let lrcResult = Self.pickBestResult(from: candidates, targetDuration: track.duration)

        // 若已命中同步歌词或纯文本歌词，直接缓存并返回
        if !lrcResult.syncedLines.isEmpty || (lrcResult.plainLyrics?.isEmpty == false) {
            cache[track.id] = lrcResult
            return lrcResult
        }

        // 4. LRCLIB 未命中时，回退拉取 YouTube Music 官方静态歌词兜底
        if track.sourceID == "ytmusic",
           let ytmLyrics = await ytFallbackSource.fetchStaticLyrics(videoId: track.videoId),
           !ytmLyrics.isEmpty {
            let fallback = LyricsFetchResult(
                syncedLines: [],
                plainLyrics: ytmLyrics,
                sourceLabel: "YouTube Music 官方歌词"
            )
            cache[track.id] = fallback
            return fallback
        }

        let empty = LyricsFetchResult(syncedLines: [], plainLyrics: nil, sourceLabel: nil)
        cache[track.id] = empty
        return empty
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
        request.setValue("PureMusic/2.0 (iOS)", forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            return []
        }
        return (try? JSONDecoder().decode([LRCLibItem].self, from: data)) ?? []
    }

    private static func pickBestResult(from items: [LRCLibItem], targetDuration: TimeInterval) -> LyricsFetchResult {
        guard !items.isEmpty else {
            return LyricsFetchResult(syncedLines: [], plainLyrics: nil, sourceLabel: nil)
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
            sourceLabel: parsedLines.isEmpty ? "LRCLIB 静态歌词" : "LRCLIB 同步歌词"
        )
    }

    private static func cleanTitle(_ raw: String) -> String {
        var text = raw
        // 移除括号里的版本修饰词，例如 (Official Audio) / (Remastered) / [Lyrics]
        let patterns = [
            #"\([^)]*(?:official|audio|video|remaster|lyric|feat\.|ft\.|live|version)[^)]*\)"#,
            #"\[[^\]]*(?:official|audio|video|remaster|lyric|feat\.|ft\.|live|version)[^\]]*\]"#
        ]
        for pattern in patterns {
            text = text.replacingOccurrences(of: pattern, with: "", options: [.regularExpression, .caseInsensitive])
        }
        return text.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func primaryArtist(_ raw: String) -> String? {
        let first = raw
            .components(separatedBy: CharacterSet(charactersIn: "/,&、"))
            .first?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if first.isEmpty || first == "YouTube Music" || first == "未知歌手" {
            return nil
        }
        return first
    }
}
