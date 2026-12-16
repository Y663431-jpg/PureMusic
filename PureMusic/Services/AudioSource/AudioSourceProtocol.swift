import Foundation

enum PreferredAudioQuality: String, CaseIterable, Identifiable, Codable, Sendable {
    case lossless
    case high320
    case standard

    var id: String { rawValue }

    var title: String {
        switch self {
        case .lossless: return "无损 FLAC"
        case .high320: return "320K 极高"
        case .standard: return "标准音质"
        }
    }

    var shortTitle: String {
        switch self {
        case .lossless: return "无损"
        case .high320: return "320K"
        case .standard: return "标准"
        }
    }
}

enum SearchChannel: String, CaseIterable, Identifiable, Sendable {
    case aggregated
    case netease

    var id: String { rawValue }

    var title: String {
        switch self {
        case .aggregated: return "全网无损聚合"
        case .netease: return "网易云 320K"
        }
    }
}

struct AudioStreamCandidate: Identifiable, Hashable, Sendable {
    let id: String
    let url: URL
    let headers: [String: String]
    let qualityLabel: String
    let shortQualityLabel: String
    let sourceName: String
    let bitrate: Int
    let fileExtension: String
    let contentType: String

    init(
        url: URL,
        headers: [String: String] = [:],
        qualityLabel: String,
        shortQualityLabel: String,
        sourceName: String = "聚合音源",
        bitrate: Int = 320,
        fileExtension: String = "mp3",
        contentType: String = "audio/mpeg"
    ) {
        self.id = "\(sourceName)_\(fileExtension)_\(bitrate)_\(url.absoluteString.hashValue)"
        self.url = url
        self.headers = headers
        self.qualityLabel = qualityLabel
        self.shortQualityLabel = shortQualityLabel
        self.sourceName = sourceName
        self.bitrate = bitrate
        self.fileExtension = fileExtension
        self.contentType = contentType
    }
}

struct ResolvedAudioStream: Hashable, Sendable {
    let url: URL
    let headers: [String: String]
    let qualityLabel: String
    let shortQualityLabel: String
    let candidates: [AudioStreamCandidate]

    init(
        url: URL,
        headers: [String: String] = [:],
        qualityLabel: String = "320K MP3",
        shortQualityLabel: String = "320K",
        candidates: [AudioStreamCandidate] = []
    ) {
        self.url = url
        self.headers = headers
        self.qualityLabel = qualityLabel
        self.shortQualityLabel = shortQualityLabel
        if candidates.isEmpty {
            self.candidates = [
                AudioStreamCandidate(
                    url: url,
                    headers: headers,
                    qualityLabel: qualityLabel,
                    shortQualityLabel: shortQualityLabel
                )
            ]
        } else {
            self.candidates = candidates
        }
    }
}

enum AudioSourceError: LocalizedError {
    case invalidURL
    case emptyKeyword
    case invalidResponse
    case httpError(Int)
    case apiError(String)
    case streamNotFound
    case decodingFailed(String)

    var errorDescription: String? {
        switch self {
        case .invalidURL:
            return "无效的请求地址"
        case .emptyKeyword:
            return "请输入搜索关键词"
        case .invalidResponse:
            return "服务器返回了无效响应"
        case .httpError(let code):
            return "网络请求失败（HTTP \(code)）"
        case .apiError(let message):
            return "音源解析失败：\(message)"
        case .streamNotFound:
            return "未获取到可用的高音质完整音频流，请切换歌曲或稍后重试"
        case .decodingFailed(let detail):
            return "数据解析失败：\(detail)"
        }
    }
}

protocol AudioSourceProtocol: Sendable {
    var id: String { get }
    var name: String { get }
    func search(keyword: String, page: Int, channel: SearchChannel) async throws -> [Track]
    func resolveStream(for track: Track, preferredQuality: PreferredAudioQuality) async throws -> ResolvedAudioStream
}

extension AudioSourceProtocol {
    func search(keyword: String, page: Int) async throws -> [Track] {
        try await search(keyword: keyword, page: page, channel: .aggregated)
    }
}
