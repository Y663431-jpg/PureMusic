import Foundation

struct LyricsFetchResult: Sendable {
    let syncedLines: [LyricLine]
    let plainLyrics: String?
    let sourceLabel: String?
}

actor LyricsService {
    static let shared = LyricsService()

    private let session: URLSession
    private let aggregator = DomesticMusicAggregatorSource()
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

        // 1. 优先拉取网易云官方同步歌词（毫秒级精确时间轴，国内直连最稳）
        if track.sourceID == "netease" {
            let wyLines = await aggregator.fetchNeteaseLyrics(songId: track.songId)
            if !wyLines.isEmpty {
                let res = LyricsFetchResult(syncedLines: wyLines, plainLyrics: nil, sourceLabel: "网易云同步歌词")
                cache[track.id] = res
                return res
            }
        } else if let matchedWY = await aggregator.findMatchingNeteaseTrack(title: track.title, artist: track.artist) {
            let wyLines = await aggregator.fetchNeteaseLyrics(songId: matchedWY.songId)
            if !wyLines.isEmpty {
                let res = LyricsFetchResult(syncedLines: wyLines, plainLyrics: nil, sourceLabel: "网易云同步歌词")
                cache[track.id] = res
                return res
            }
        }

        // 2. 其次尝试酷我官方同步歌词
        if track.sourceID == "kuwo" {
            let kuwoLines = await aggregator.fetchKuwoLyrics(rid: track.songId)
            if !kuwoLines.isEmpty {
                let res = LyricsFetchResult(syncedLines: kuwoLines, plainLyrics: nil, sourceLabel: "酷我同步歌词")
                cache[track.id] = res
                return res
            }
        }

        // 3. 最终兜底：lrclib.net 开源同步歌词库（适合欧美/日韩及冷门曲目）
        let lrcRes = await fetchFromLRCLib(track: track)
        cache[track.id] = lrcRes
        return lrcRes
    }

    // MARK: - LRCLIB Fallback

    private struct LRCLibItem: Decodable {
        let trackName: String?
        let artistName: String?
        let duration: Double?
        let syncedLyrics: String?
        let plainLyrics: String?
    }

    private func fetchFromLRCLib(track: Track) async -> LyricsFetchResult {
        let cleanTitle = Self.cleanTitle(track.title)
        let primaryArtist = Self.primaryArtist(track.artist)

        var candidates: [LRCLibItem] = []

        if !cleanTitle.isEmpty {
            if let exact = try? await queryLRCLib(trackName: cleanTitle, artistName: primaryArtist), !exact.isEmpty {
                candidates = exact
            }
        }
        if candidates.isEmpty, !cleanTitle.isEmpty {
            let combined = [cleanTitle, primaryArtist].compactMap { $0 }.joined(separator: " ")
            if !combined.isEmpty, let combinedRes = try? await queryLRCLib(query: combined), !combinedRes.isEmpty {
                candidates = combinedRes
            }
        }
        if candidates.isEmpty, !cleanTitle.isEmpty {
            if let titleOnly = try? await queryLRCLib(query: cleanTitle), !titleOnly.isEmpty {
                candidates = titleOnly
            }
        }

        guard !candidates.isEmpty else {
            return LyricsFetchResult(syncedLines: [], plainLyrics: nil, sourceLabel: nil)
        }

        let syncedItems = candidates.filter {
            guard let synced = $0.syncedLyrics else { return false }
            return !synced.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }

        let pool = syncedItems.isEmpty ? candidates : syncedItems
        let best = pool.min { lhs, rhs in
            let lDiff = abs((lhs.duration ?? track.duration) - track.duration)
            let rDiff = abs((rhs.duration ?? track.duration) - track.duration)
            return lDiff < rDiff
        } ?? pool[0]

        let parsedLines = best.syncedLyrics.map { LRCParser.parse($0) } ?? []
        return LyricsFetchResult(
            syncedLines: parsedLines,
            plainLyrics: best.plainLyrics?.trimmingCharacters(in: .whitespacesAndNewlines),
            sourceLabel: parsedLines.isEmpty ? "LRCLIB 静态歌词" : "LRCLIB 同步歌词"
        )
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
        request.setValue("PureMusic/3.0 (iOS)", forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            return []
        }
        return (try? JSONDecoder().decode([LRCLibItem].self, from: data)) ?? []
    }

    private static func cleanTitle(_ raw: String) -> String {
        var text = raw
        let patterns = [
            #"\([^)]*(?:official|audio|video|remaster|lyric|feat\.|ft\.|live|version|伴奏)[^)]*\)"#,
            #"\[[^\]]*(?:official|audio|video|remaster|lyric|feat\.|ft\.|live|version|伴奏)[^\]]*\]"#,
            #"（[^）]*(?:电视剧|插曲|片尾曲|主题曲|Live|版)[^）]*）"#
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
        if first.isEmpty || first == "未知歌手" {
            return nil
        }
        return first
    }
}
