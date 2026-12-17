import Foundation

struct LyricsFetchResult: Sendable {
    let syncedLines: [LyricLine]
    let plainLyrics: String?
    let sourceLabel: String?
    var timings: [UUID: [VocalCue]] = [:]
}

struct VocalCue: Sendable {
    let start: TimeInterval
    let duration: TimeInterval
    let text: String
}

enum VocalParser {
    static func parse(_ raw: String, relative: Bool) -> LyricsFetchResult? {
        guard let header = try? NSRegularExpression(pattern: #"^\[(\d+),(\d+)\]"#),
              let token = try? NSRegularExpression(pattern: #"\((\d+),(\d+)(?:,\d+)?\)(.*?)(?=\(\d+,\d+(?:,\d+)?\)|$)"#)
        else { return nil }
        let advance = LRCParser.advance(in: raw)
        var lines: [LyricLine] = []
        var timings: [UUID: [VocalCue]] = [:]
        for row in raw.components(separatedBy: .newlines) {
            let text = row as NSString
            let range = NSRange(location: 0, length: text.length)
            guard let match = header.firstMatch(in: row, range: range),
                  let base = Double(text.substring(with: match.range(at: 1))) else { continue }
            var cues: [VocalCue] = []
            for part in token.matches(in: row, range: range) {
                let word = text.substring(with: part.range(at: 3))
                guard !word.isEmpty,
                      let ms = Double(text.substring(with: part.range(at: 1))),
                      let length = Double(text.substring(with: part.range(at: 2))) else { continue }
                let start = (relative ? base + ms : ms) / 1000 - advance
                cues.append(VocalCue(start: start, duration: max(0.01, length / 1000), text: word))
            }
            guard !cues.isEmpty else { continue }
            let line = LyricLine(time: base / 1000 - advance, text: cues.map(\.text).joined())
            lines.append(line)
            timings[line.id] = cues
        }
        guard !lines.isEmpty else { return nil }
        return LyricsFetchResult(syncedLines: lines.sorted { $0.time < $1.time }, plainLyrics: nil,
                                 sourceLabel: "网易云逐字歌词", timings: timings)
    }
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

    private func timedLyrics(_ id: String) async -> LyricsFetchResult? {
        guard id.allSatisfy(\.isNumber),
              let url = URL(string: "https://music.163.com/api/song/lyric/v1?id=\(id)&lv=-1&kv=-1&tv=-1&yv=-1&ytv=-1&yrv=-1")
        else { return nil }
        var request = URLRequest(url: url, timeoutInterval: 5)
        request.setValue("https://music.163.com/", forHTTPHeaderField: "Referer")
        request.setValue(DomesticMusicAggregatorSource.browserUserAgent, forHTTPHeaderField: "User-Agent")
        guard let (data, _) = try? await session.data(for: request),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        func lyric(_ key: String) -> String? {
            (json[key] as? [String: Any])?["lyric"] as? String
        }
        for key in ["yrc", "klyric"] {
            if let raw = lyric(key), let parsed = VocalParser.parse(raw, relative: key == "klyric") {
                return parsed
            }
        }
        guard let raw = lyric("lrc") else { return nil }
        let lines = LRCParser.parse(raw)
        guard !lines.isEmpty else { return nil }
        return LyricsFetchResult(syncedLines: lines, plainLyrics: nil, sourceLabel: "网易云同步歌词")
    }

    // Preserve the local recording's timestamps. Borrow word cues only for
    // matching text with a consistent alignment across the song.
    static func align(_ native: [LyricLine], with other: LyricsFetchResult) -> LyricsFetchResult {
        let fallback = LyricsFetchResult(syncedLines: native, plainLyrics: nil, sourceLabel: "酷我同步歌词")
        guard !other.timings.isEmpty else { return fallback }
        func key(_ line: LyricLine) -> String {
            line.text.filter { !$0.isWhitespace && !$0.isPunctuation }.lowercased()
        }
        let candidates = Dictionary(grouping: other.syncedLines, by: key)
        let groups = Dictionary(grouping: native, by: key)
        let deltas = native.compactMap { line -> Double? in
            let k = key(line)
            guard k.count >= 3, groups[k]?.count == 1, let rows = candidates[k], rows.count == 1 else { return nil }
            return line.time - rows[0].time
        }.sorted()
        guard deltas.count >= 3 else { return fallback }
        let shift = deltas[deltas.count / 2]
        guard deltas.filter({ abs($0 - shift) < 0.35 }).count * 4 >= deltas.count * 3 else { return fallback }
        var timings: [UUID: [VocalCue]] = [:]
        for line in native {
            let expected = line.time - shift
            guard let match = candidates[key(line)]?.min(by: { abs($0.time - expected) < abs($1.time - expected) }),
                  abs(match.time - expected) < 0.35,
                  let cues = other.timings[match.id], cues.map(\.text).joined() == line.text else { continue }
            timings[line.id] = cues.map {
                VocalCue(start: $0.start + (line.time - match.time), duration: $0.duration, text: $0.text)
            }
        }
        guard !timings.isEmpty else { return fallback }
        return LyricsFetchResult(syncedLines: native, plainLyrics: nil, sourceLabel: "酷我同步 · 网易云逐字", timings: timings)
    }

    func fetchLyrics(for track: Track) async -> LyricsFetchResult {
        if let cached = cache[track.id] {
            return cached
        }

        async let native: [LyricLine] = track.sourceID == "kuwo" ? aggregator.fetchKuwoLyrics(rid: track.songId) : []
        var id: String?
        if track.sourceID == "netease" {
            id = track.songId
        } else if let match = await aggregator.findMatchingNeteaseTrack(title: track.title, artist: track.artist),
                  match.artist.localizedCaseInsensitiveContains(track.leadArtist),
                  track.duration == 0 || match.duration == 0 || abs(match.duration - track.duration) < 6 {
            id = match.songId
        }
        if let id {
            if let timed = await timedLyrics(id) {
                let lines = await native
                let result = lines.isEmpty ? timed : Self.align(lines, with: timed)
                cache[track.id] = result
                return result
            }
            let original = await native
            let lines = original.isEmpty ? await aggregator.fetchNeteaseLyrics(songId: id) : []
            if !lines.isEmpty {
                let result = LyricsFetchResult(syncedLines: lines, plainLyrics: nil, sourceLabel: "网易云同步歌词")
                cache[track.id] = result
                return result
            }
        }

        // 2. 其次尝试酷我官方同步歌词
        if track.sourceID == "kuwo" {
            let kuwoLines = await native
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
