import Foundation
import SwiftUI
import UniformTypeIdentifiers
import Combine

struct LibraryBackupDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }

    var data: Data

    init(data: Data) {
        self.data = data
    }

    init(configuration: ReadConfiguration) throws {
        guard let content = configuration.file.regularFileContents else {
            throw CocoaError(.fileReadCorruptFile)
        }
        self.data = content
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

@MainActor
final class LibraryStore: ObservableObject {
    static let shared = LibraryStore()

    @Published private(set) var favorites: [Track] = []
    @Published private(set) var playlists: [Playlist] = []
    @Published private(set) var recentTracks: [Track] = []
    @Published private(set) var searchHistory: [String] = []

    private struct PersistedState: Codable {
        var favorites: [Track]
        var playlists: [Playlist]
        var recentTracks: [Track]
        var searchHistory: [String]
    }

    private let fileManager = FileManager.default

    private var storageDirectoryURL: URL {
        let docs = fileManager.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return docs.appendingPathComponent("PureMusicData", isDirectory: true)
    }

    private var storageFileURL: URL {
        storageDirectoryURL.appendingPathComponent("library.json")
    }

    private init() {
        load()
    }

    // MARK: - Favorites

    func isFavorite(_ track: Track) -> Bool {
        favorites.contains { $0.id == track.id }
    }

    func toggleFavorite(_ track: Track) {
        if let idx = favorites.firstIndex(where: { $0.id == track.id }) {
            UserPreferenceEngine.shared.score(track, -5)
            favorites.remove(at: idx)
        } else {
            UserPreferenceEngine.shared.score(track, 5)
            favorites.insert(track, at: 0)
        }
        HapticManager.shared.impact(.light)
        save()
    }

    // MARK: - Playlists

    @discardableResult
    func createPlaylist(name: String) -> Playlist {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalName = trimmed.isEmpty ? "新建歌单 \(playlists.count + 1)" : trimmed
        let playlist = Playlist(name: finalName)
        playlists.insert(playlist, at: 0)
        HapticManager.shared.notification(.success)
        save()
        return playlist
    }

    func saveMix(name: String, tracks: [Track]) {
        guard !tracks.isEmpty else { return }
        if playlists.contains(where: { $0.name == name && $0.tracks.map(\.id) == tracks.map(\.id) }) { return }
        playlists.insert(Playlist(name: name, tracks: tracks), at: 0)
        HapticManager.shared.notification(.success)
        save()
    }

    func renamePlaylist(_ playlistID: UUID, newName: String) {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let idx = playlists.firstIndex(where: { $0.id == playlistID })
        else { return }
        playlists[idx].name = trimmed
        save()
    }

    func deletePlaylist(_ playlistID: UUID) {
        playlists.removeAll { $0.id == playlistID }
        save()
    }

    func addTrack(_ track: Track, to playlistID: UUID) {
        guard let idx = playlists.firstIndex(where: { $0.id == playlistID }) else { return }
        if !playlists[idx].tracks.contains(where: { $0.id == track.id }) {
            playlists[idx].tracks.insert(track, at: 0)
            HapticManager.shared.notification(.success)
            save()
        }
    }

    func removeTrack(_ trackID: String, from playlistID: UUID) {
        guard let idx = playlists.firstIndex(where: { $0.id == playlistID }) else { return }
        playlists[idx].tracks.removeAll { $0.id == trackID }
        save()
    }

    // MARK: - Recent & Search History

    func recordPlayed(_ track: Track) {
        recentTracks.removeAll { $0.id == track.id }
        recentTracks.insert(track, at: 0)
        if recentTracks.count > 100 {
            recentTracks = Array(recentTracks.prefix(100))
        }
        save()
    }

    func recordSearchKeyword(_ keyword: String) {
        let trimmed = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        searchHistory.removeAll { $0.caseInsensitiveCompare(trimmed) == .orderedSame }
        searchHistory.insert(trimmed, at: 0)
        if searchHistory.count > 15 {
            searchHistory = Array(searchHistory.prefix(15))
        }
        save()
    }

    func clearSearchHistory() {
        searchHistory.removeAll()
        save()
    }

    // MARK: - JSON Backup Export & Import

    func makeBackupDocument() throws -> LibraryBackupDocument {
        let payload = LibraryBackupPayload(
            version: 2,
            exportedAt: Date(),
            favorites: favorites,
            playlists: playlists,
            preferences: UserPreferenceEngine.shared.profile
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(payload)
        return LibraryBackupDocument(data: data)
    }

    func exportBackupJSONString() throws -> String {
        let doc = try makeBackupDocument()
        return String(data: doc.data, encoding: .utf8) ?? "{}"
    }

    @discardableResult
    func importBackupJSON(from data: Data, replaceExisting: Bool = false) throws -> String {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let payload = try decoder.decode(LibraryBackupPayload.self, from: data)

        let engine = UserPreferenceEngine.shared
        let previous = Set(favorites.map(\.id))
        engine.restore(payload.preferences, replacing: replaceExisting,
                       newFavorites: payload.favorites.filter { replaceExisting || !previous.contains($0.id) })
        if replaceExisting {
            favorites = payload.favorites
            playlists = payload.playlists
        } else {
            // 智能合并去重
            let existingFavIDs = Set(favorites.map(\.id))
            let newFavs = payload.favorites.filter { !existingFavIDs.contains($0.id) }
            favorites.append(contentsOf: newFavs)

            for incoming in payload.playlists {
                if let idx = playlists.firstIndex(where: { $0.id == incoming.id || $0.name == incoming.name }) {
                    let existingIDs = Set(playlists[idx].tracks.map(\.id))
                    let delta = incoming.tracks.filter { !existingIDs.contains($0.id) }
                    playlists[idx].tracks.append(contentsOf: delta)
                } else {
                    playlists.append(incoming)
                }
            }
        }

        save()
        HapticManager.shared.notification(.success)
        return "导入成功：共包含 \(payload.favorites.count) 首收藏与 \(payload.playlists.count) 个歌单"
    }

    // MARK: - Persistence

    private func load() {
        guard let data = try? Data(contentsOf: storageFileURL) else { return }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let state = try? decoder.decode(PersistedState.self, from: data) else { return }
        self.favorites = state.favorites
        self.playlists = state.playlists
        self.recentTracks = state.recentTracks
        self.searchHistory = state.searchHistory
    }

    private func save() {
        if !fileManager.fileExists(atPath: storageDirectoryURL.path) {
            try? fileManager.createDirectory(at: storageDirectoryURL, withIntermediateDirectories: true)
        }
        let state = PersistedState(
            favorites: favorites,
            playlists: playlists,
            recentTracks: recentTracks,
            searchHistory: searchHistory
        )
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        if let data = try? encoder.encode(state) {
            try? data.write(to: storageFileURL, options: .atomic)
        }
    }
}
