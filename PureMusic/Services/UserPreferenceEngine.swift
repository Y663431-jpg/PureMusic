import Foundation
import Combine

extension Track {
    var leadArtist: String {
        artist.components(separatedBy: CharacterSet(charactersIn: "/&、,;"))
            .first?.trimmingCharacters(in: .whitespacesAndNewlines) ?? artist
    }

    var radioKey: String {
        (leadArtist + "|" + title).lowercased().filter { !$0.isWhitespace }
    }
}

struct ListeningProfile: Codable {
    var songs: [String: Int] = [:]
    var artists: [String: Int] = [:]
    var blocked: [String: Track] = [:]
    var cooldown: [String: Date] = [:]
    var recent: [String] = []

    mutating func score(_ track: Track, _ value: Int) {
        songs[track.radioKey] = min(1000000, max(-1000000, songs[track.radioKey] ?? 0)) + value
        artists[track.leadArtist] = min(1000000, max(-1000000, artists[track.leadArtist] ?? 0)) + value
    }

    var excluded: Set<String> {
        Set(recent).union(blocked.keys).union(cooldown.filter { $0.value > Date() }.keys)
    }

    var seeds: [String] {
        var weights = artists
        for key in recent {
            let name = String(key.prefix { $0 != "|" })
            if !weights.keys.contains(where: { $0.lowercased().filter { !$0.isWhitespace } == name }) {
                weights[name] = 1
            }
        }
        return weights.filter { $0.value > 0 && !$0.key.isEmpty && $0.key != "未知歌手" }
            .sorted { $0.value > $1.value }.prefix(10).map(\.key)
    }
}

@MainActor
final class UserPreferenceEngine: ObservableObject {
    static let shared = UserPreferenceEngine()
    private let url = URL.documentsDirectory.appendingPathComponent("ListeningProfile.json")
    @Published private(set) var profile = ListeningProfile()
    private var pendingSkip: Track?
    private var consecutive = false

    private init() {
        if let data = try? Data(contentsOf: url),
           let saved = try? JSONDecoder().decode(ListeningProfile.self, from: data) {
            profile = saved
        } else {
            for song in LibraryStore.shared.favorites { profile.score(song, 5) }
            for song in AudioCacheManager.shared.cachedTracks { profile.score(song, 4) }
            for song in LibraryStore.shared.recentTracks {
                if !profile.recent.contains(song.radioKey) { profile.recent.append(song.radioKey) }
                profile.artists[song.leadArtist, default: 0] += 1
            }
            save()
        }
    }

    private func save() {
        profile.cooldown = profile.cooldown.filter { $0.value > Date() }
        if let data = try? JSONEncoder().encode(profile) {
            try? data.write(to: url, options: .atomic)
        }
    }

    func score(_ track: Track, _ value: Int) {
        profile.score(track, value)
        save()
    }

    func played(_ track: Track) {
        profile.recent.removeAll { $0 == track.radioKey }
        profile.recent.insert(track.radioKey, at: 0)
        profile.recent = Array(profile.recent.prefix(120))
        save()
    }

    func finish(quickSkip track: Track?) {
        guard let track else {
            pendingSkip = nil
            consecutive = false
            return
        }
        if !consecutive {
            pendingSkip = track
            consecutive = true
            return
        }
        for skipped in [pendingSkip, track].compactMap({ $0 }) {
            profile.score(skipped, -2)
            profile.cooldown[skipped.radioKey] = Date().addingTimeInterval(86400)
        }
        pendingSkip = nil
        save()
    }

    func dislike(_ track: Track) {
        guard profile.blocked[track.radioKey] == nil else { return }
        profile.blocked[track.radioKey] = track
        score(track, -5)
    }

    func clearBlocked() {
        profile.blocked.removeAll()
        save()
    }

    func reset() {
        finish(quickSkip: nil)
        profile = ListeningProfile(blocked: profile.blocked)
        save()
    }

    func restore(_ incoming: ListeningProfile?, replacing: Bool, newFavorites: [Track]) {
        finish(quickSkip: nil)
        if replacing { profile = ListeningProfile() }
        if let incoming {
            // Repeated imports must not multiply scores.
            func stronger(_ a: Int, _ b: Int) -> Int { a.magnitude >= b.magnitude ? a : b }
            profile.songs.merge(incoming.songs, uniquingKeysWith: stronger)
            profile.artists.merge(incoming.artists, uniquingKeysWith: stronger)
            profile.blocked.merge(incoming.blocked) { local, _ in local }
            profile.cooldown.merge(incoming.cooldown, uniquingKeysWith: max)
            var seen = Set<String>()
            profile.recent = Array((profile.recent + incoming.recent).filter { seen.insert($0).inserted }.prefix(120))
        } else {
            for song in newFavorites { profile.score(song, 5) }
        }
        save()
    }
}
