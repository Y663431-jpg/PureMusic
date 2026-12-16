import Foundation

struct RadioPick {
    let track: Track
    let reason: String
}

struct PersonalRadioService {
    let source: DomesticMusicAggregatorSource

    func batch(profile: ListeningProfile, queued: [Track]) async -> [RadioPick] {
        let seeds = profile.seeds
        async let domestic = chart(3778678)
        async let western = chart(2809513713)
        async let releases = chart(3779629)
        var artists = Array(seeds.prefix(2))
        if let extra = seeds.dropFirst(2).randomElement() { artists.append(extra) }
        let selectedArtists = artists
        async let related = search(selectedArtists, page: 1)
        let (cn, us, fresh, matches) = await (domestic, western, releases, related)
        guard !Task.isCancelled else { return [] }

        var seen = profile.excluded.union(queued.map(\.radioKey))
        var ids = Set(queued.map(\.id))
        var picks: [RadioPick] = []
        func add(_ tracks: [Track], until limit: Int, reason: String) {
            for song in tracks.shuffled() {
                if picks.count >= limit { break }
                guard !seen.contains(song.radioKey), !ids.contains(song.id) else { continue }
                seen.insert(song.radioKey)
                ids.insert(song.id)
                picks.append(RadioPick(track: song, reason: reason))
            }
        }
        let familiar = "根据你常听的歌手推荐"
        add(matches, until: 7, reason: familiar)
        if !artists.isEmpty && picks.count < 7 {
            let more = await search(artists, page: Int.random(in: 2...5))
            add(more, until: 7, reason: familiar)
        }
        let count = picks.count
        add(cn, until: count + (10 - count) / 3, reason: "热歌榜精选")
        add(us, until: count + 2 * (10 - count) / 3, reason: "欧美流行热歌")
        add(fresh, until: 10, reason: "新歌榜精选")
        add(cn + us, until: 10, reason: "流行热歌精选")
        if picks.count < 10 && !Task.isCancelled {
            let fallback = ["周杰伦", "邓紫棋", "林俊杰", "陈奕迅", "告五人", "孙燕姿",
                            "Taylor Swift", "Adele", "Bruno Mars", "The Weeknd", "Ed Sheeran"]
            let popular = await search(Array(fallback.shuffled().prefix(4)), page: 1)
            add(popular, until: 10, reason: "华语与欧美流行精选")
            add(matches, until: 10, reason: familiar)
        }
        return picks.shuffled()
    }

    private func search(_ artists: [String], page: Int) async -> [Track] {
        await withTaskGroup(of: [Track].self) { group in
            for artist in artists {
                group.addTask {
                    let songs = try? await source.search(keyword: artist, page: page)
                    return (songs ?? []).filter { $0.artist.localizedCaseInsensitiveContains(artist) }
                }
            }
            var results: [Track] = []
            for await tracks in group { results += tracks }
            return results
        }
    }

    // Keep the original Netease ID for synchronized lyrics and the existing
    // lossless resolver, which checks Kuwo FLAC before Netease 320K.
    private func chart(_ id: Int) async -> [Track] {
        guard let url = URL(string: "https://music.163.com/api/playlist/detail?id=\(id)") else { return [] }
        var request = URLRequest(url: url, timeoutInterval: 8)
        request.setValue("https://music.163.com/", forHTTPHeaderField: "Referer")
        request.setValue(DomesticMusicAggregatorSource.browserUserAgent, forHTTPHeaderField: "User-Agent")
        guard let (data, _) = try? await URLSession.shared.data(for: request),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let result = root["result"] as? [String: Any],
              let songs = result["tracks"] as? [[String: Any]] else { return [] }
        return songs.compactMap { song in
            guard let number = song["id"] as? Int, let title = song["name"] as? String,
                  let artists = song["artists"] as? [[String: Any]],
                  let album = song["album"] as? [String: Any] else { return nil }
            let names = artists.compactMap { $0["name"] as? String }.joined(separator: " / ")
            let art = (album["picUrl"] as? String ?? "").replacingOccurrences(of: "http://", with: "https://")
            return Track(songId: String(number), title: title, artist: names, album: album["name"] as? String,
                         coverURLString: art.isEmpty ? "" : art + "?param=800y800",
                         duration: (song["duration"] as? Double ?? 0) / 1000,
                         sourceID: "netease", qualityLabel: "320K")
        }
    }
}
