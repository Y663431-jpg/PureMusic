import Foundation

struct Playlist: Identifiable, Codable, Hashable {
    let id: UUID
    var name: String
    var createdAt: Date
    var tracks: [Track]

    init(
        id: UUID = UUID(),
        name: String,
        createdAt: Date = Date(),
        tracks: [Track] = []
    ) {
        self.id = id
        self.name = name
        self.createdAt = createdAt
        self.tracks = tracks
    }
}

struct LibraryBackupPayload: Codable {
    var version: Int = 1
    var exportedAt: Date = Date()
    var favorites: [Track]
    var playlists: [Playlist]
    var preferences: ListeningProfile?
}

enum PlaybackMode: String, CaseIterable, Codable {
    case listLoop
    case singleLoop
    case shuffle

    var title: String {
        switch self {
        case .listLoop: return "列表循环"
        case .singleLoop: return "单曲循环"
        case .shuffle: return "随机播放"
        }
    }

    var iconName: String {
        switch self {
        case .listLoop: return "repeat"
        case .singleLoop: return "repeat.1"
        case .shuffle: return "shuffle"
        }
    }

    var next: PlaybackMode {
        switch self {
        case .listLoop: return .singleLoop
        case .singleLoop: return .shuffle
        case .shuffle: return .listLoop
        }
    }
}

enum SleepTimerOption: Int, CaseIterable, Identifiable {
    case off = 0
    case minutes15 = 15
    case minutes30 = 30
    case minutes45 = 45
    case minutes60 = 60
    case endOfTrack = -1

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .off: return "关闭定时"
        case .minutes15: return "15 分钟"
        case .minutes30: return "30 分钟"
        case .minutes45: return "45 分钟"
        case .minutes60: return "60 分钟"
        case .endOfTrack: return "播完当前歌曲"
        }
    }
}
