import Foundation

struct Track: Identifiable, Codable, Hashable {
    let id: String
    let videoId: String
    let title: String
    let artist: String
    let album: String?
    let coverURLString: String
    let duration: TimeInterval
    let sourceID: String
    var qualityLabel: String?

    init(
        id: String? = nil,
        videoId: String,
        title: String,
        artist: String,
        album: String? = nil,
        coverURLString: String,
        duration: TimeInterval,
        sourceID: String = "ytmusic",
        qualityLabel: String? = nil
    ) {
        self.id = id ?? "\(sourceID)_\(videoId)"
        self.videoId = videoId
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
