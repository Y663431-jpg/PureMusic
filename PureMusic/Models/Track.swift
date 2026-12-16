import Foundation

struct Track: Identifiable, Codable, Hashable {
    let id: String
    let bvid: String
    let title: String
    let artist: String
    let coverURLString: String
    let duration: TimeInterval
    let sourceID: String
    var cid: Int?
    var playCount: Int?
    var qualityLabel: String?

    init(
        id: String? = nil,
        bvid: String,
        title: String,
        artist: String,
        coverURLString: String,
        duration: TimeInterval,
        sourceID: String = "bilibili",
        cid: Int? = nil,
        playCount: Int? = nil,
        qualityLabel: String? = nil
    ) {
        self.id = id ?? "\(sourceID)_\(bvid)"
        self.bvid = bvid
        self.title = title
        self.artist = artist
        self.coverURLString = coverURLString
        self.duration = max(0, duration)
        self.sourceID = sourceID
        self.cid = cid
        self.playCount = playCount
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

    var formattedPlayCount: String? {
        guard let count = playCount, count > 0 else { return nil }
        if count >= 100_000_000 {
            return String(format: "%.1f亿播放", Double(count) / 100_000_000.0)
        } else if count >= 10_000 {
            return String(format: "%.1f万播放", Double(count) / 10_000.0)
        }
        return "\(count)播放"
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
