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

    init(
        id: String? = nil,
        bvid: String,
        title: String,
        artist: String,
        coverURLString: String,
        duration: TimeInterval,
        sourceID: String = "bilibili",
        cid: Int? = nil
    ) {
        self.id = id ?? "\(sourceID)_\(bvid)"
        self.bvid = bvid
        self.title = title
        self.artist = artist
        self.coverURLString = coverURLString
        self.duration = max(0, duration)
        self.sourceID = sourceID
        self.cid = cid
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
