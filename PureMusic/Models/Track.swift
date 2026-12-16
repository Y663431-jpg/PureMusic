import Foundation

struct Track: Identifiable, Codable, Hashable {
    let id: String
    /// 对应来源平台的歌曲 ID（酷我 rid / 网易云 id / 自定义源 id）
    let songId: String
    let title: String
    let artist: String
    let album: String?
    let coverURLString: String
    let duration: TimeInterval
    /// 音源标识："kuwo" / "netease" / "custom_api"
    let sourceID: String
    var qualityLabel: String?

    init(
        id: String? = nil,
        songId: String,
        title: String,
        artist: String,
        album: String? = nil,
        coverURLString: String,
        duration: TimeInterval,
        sourceID: String = "kuwo",
        qualityLabel: String? = nil
    ) {
        self.id = id ?? "\(sourceID)_\(songId)"
        self.songId = songId
        self.title = title
        self.artist = artist
        self.album = album
        self.coverURLString = coverURLString
        self.duration = max(0, duration)
        self.sourceID = sourceID
        self.qualityLabel = qualityLabel
    }

    var coverURL: URL? {
        guard !coverURLString.isEmpty else { return nil }
        if coverURLString.hasPrefix("//") {
            return URL(string: "https:" + coverURLString)
        }
        return URL(string: coverURLString)
    }

    var formattedDuration: String {
        Self.formatTime(duration)
    }

    var platformDisplayName: String {
        switch sourceID {
        case "kuwo": return "酷我高音质"
        case "netease": return "网易云 320K"
        case "custom_api": return "自定义源"
        default: return sourceID
        }
    }

    static func formatTime(_ seconds: TimeInterval) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "00:00" }
        let totalSeconds = Int(seconds.rounded(.down))
        let hours = totalSeconds / 3600
        let minutes = (totalSeconds % 3600) / 60
        let secs = totalSeconds % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, secs)
        }
        return String(format: "%02d:%02d", minutes, secs)
    }
}
