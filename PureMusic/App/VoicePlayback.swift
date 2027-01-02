import AppIntents
import Foundation
import Intents

// Only resolve names against the user's own library and playback history.
// Siri can ask for resolution more than once. Start audio only in handle().
@MainActor
private struct VoiceSelection {
    let id: String
    let title: String
    let tracks: [Track]
    let resume: Bool

    var item: INMediaItem {
        INMediaItem(identifier: id, title: title, type: id.hasPrefix("song:") ? .song : .playlist, artwork: nil)
    }

    static func current() -> VoiceSelection? {
        let player = AudioPlayerManager.shared
        if let song = player.currentTrack {
            return VoiceSelection(id: "continue", title: song.title, tracks: [song], resume: true)
        }
        let library = LibraryStore.shared
        let songs = library.recentTracks.isEmpty ? library.favorites : library.recentTracks
        guard let first = songs.first else { return nil }
        return VoiceSelection(id: "continue", title: first.title, tracks: songs, resume: false)
    }

    static func resolve(_ intent: INPlayMediaIntent) -> VoiceSelection? {
        let input = intent.mediaItems?.first
        let search = intent.mediaSearch
        let id = input?.identifier ?? search?.mediaIdentifier ?? ""
        let library = LibraryStore.shared
        func key(_ value: String?) -> String {
            (value ?? "").folding(options: [.caseInsensitive, .widthInsensitive], locale: .current)
                .components(separatedBy: .whitespacesAndNewlines).joined()
        }
        let name = key(search?.mediaName ?? input?.title ?? intent.mediaContainer?.title)
        let artist = key(search?.artistName)
        let album = key(search?.albumName)
        if id == "continue" { return current() }
        if id.isEmpty && artist.isEmpty && album.isEmpty &&
            ["", "音乐", "歌曲", "播放音乐", "继续播放", "music"].contains(name) {
            return current()
        }
        func list(_ identifier: String, _ title: String, _ songs: [Track]) -> VoiceSelection? {
            guard !songs.isEmpty else { return nil }
            return VoiceSelection(id: identifier, title: title, tracks: songs, resume: false)
        }
        if id == "favorites" || (id.isEmpty && ["我喜欢","我喜欢的音乐","我的收藏","收藏","favorites"].contains(name)) {
            return list("favorites", "我喜欢", library.favorites)
        }
        if id == "recent" || (id.isEmpty && ["最近播放","最近听过","最近听的歌"].contains(name)) {
            return list("recent", "最近播放", library.recentTracks)
        }
        if let playlist = library.playlists.first(where: {
            id == "list:" + $0.id.uuidString || (id.isEmpty && !name.isEmpty && key($0.name) == name)
        }) {
            return list("list:" + playlist.id.uuidString, playlist.name, playlist.tracks)
        }
        var pool = library.recentTracks + library.favorites
        pool += library.playlists.flatMap(\.tracks)
        pool += AudioPlayerManager.shared.queue
        var seen = Set<String>()
        let songs = pool.filter { seen.insert($0.id).inserted }
        if let track = songs.first(where: { id == "song:" + $0.id }) {
            return list("song:" + track.id, track.title, [track])
        }
        if id.hasPrefix("artist:") || id.hasPrefix("album:") {
            let byArtist = id.hasPrefix("artist:")
            let target = String(id.dropFirst(byArtist ? 7 : 6))
            let matches = songs.filter { key(byArtist ? $0.artist : $0.album) == target }
            return list(id, input?.title ?? target, matches)
        }
        guard id.isEmpty else { return nil }
        let filtered = songs.filter { (artist.isEmpty || key($0.artist).contains(artist)) &&
                                      (album.isEmpty || key($0.album) == album) }
        if !name.isEmpty, let track = filtered.first(where: { key($0.title) == name }) {
            return list("song:" + track.id, track.title, [track])
        }
        let artistName = artist.isEmpty ? name : artist
        if !artistName.isEmpty && (name.isEmpty || name == artistName) {
            let matches = filtered.filter { key($0.artist) == artistName }
            if let first = matches.first { return list("artist:" + artistName, first.artist, matches) }
        }
        let albumName = album.isEmpty ? name : album
        guard !albumName.isEmpty, name.isEmpty || name == albumName else { return nil }
        let matches = filtered.filter { key($0.album) == albumName }
        return list("album:" + albumName, matches.first?.album ?? albumName, matches)
    }

    func start(shuffle: Bool = false) {
        let player = AudioPlayerManager.shared
        if resume {
            if !player.isPlaying && !player.isLoading { player.resume() }
        } else {
            player.playQueue(shuffle ? tracks.shuffled() : tracks)
        }
    }
}

final class VoicePlaybackHandler: NSObject, INPlayMediaIntentHandling {
    func resolveMediaItems(for intent: INPlayMediaIntent,
                           with completion: @escaping ([INPlayMediaMediaItemResolutionResult]) -> Void) {
        Task { @MainActor in
            guard let selection = VoiceSelection.resolve(intent) else {
                completion([.unsupported()])
                return
            }
            completion([.success(with: selection.item)])
        }
    }

    func handle(intent: INPlayMediaIntent, completion: @escaping (INPlayMediaIntentResponse) -> Void) {
        Task { @MainActor in
            guard let selection = VoiceSelection.resolve(intent) else {
                completion(INPlayMediaIntentResponse(code: .failure, userActivity: nil))
                return
            }
            selection.start(shuffle: intent.playShuffled == true)
            let result: INPlayMediaIntentResponseCode = AudioPlayerManager.shared.isPlaying ? .success : .inProgress
            completion(INPlayMediaIntentResponse(code: result, userActivity: nil))
        }
    }
}

// Also expose a single action that can follow "Set Playback Destination" in Shortcuts.
struct ContinueSonirIntent: AudioPlaybackIntent {
    static var title: LocalizedStringResource = "继续播放音乐"
    static var description = IntentDescription("继续当前歌曲，或从最近播放和收藏中开始播放。")

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        guard let selection = VoiceSelection.current() else {
            return .result(dialog: "请先在 Sonir 里播放或收藏一首歌。")
        }
        selection.start()
        return .result(dialog: "正在打开《\(selection.title)》。")
    }
}

struct SonirShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: ContinueSonirIntent(),
                    phrases: ["用 \(.applicationName) 继续播放", "继续播放 \(.applicationName)"],
                    shortTitle: "继续播放", systemImageName: "play.fill")
    }
}
