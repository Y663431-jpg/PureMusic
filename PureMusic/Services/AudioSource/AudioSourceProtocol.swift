import Foundation

enum SearchScope: String, CaseIterable, Identifiable, Sendable {
    case songs
    case all

    var id: String { rawValue }

    var title: String {
        switch self {
        case .songs: return "官方纯歌曲"
        case .all: return "综合结果"
        }
    }
}

struct AudioStreamCandidate: Identifiable, Hashable, Sendable {
    let id: String
    let url: URL
    let headers: [String: String]
    let qualityLabel: String
    let shortQualityLabel: String
    let bitrate: Int
    let itag: Int
    let isHLS: Bool

    init(
        url: URL,
        headers: [String: String] = [:],
        qualityLabel: String,
        shortQualityLabel: String,
        bitrate: Int = 0,
        itag: Int = 0,
        isHLS: Bool = false
    ) {
        self.id = "\(itag)_\(bitrate)_\(isHLS ? "hls" : "mp4")_\(url.absoluteString.hashValue)"
        self.url = url
        self.headers = headers
        self.qualityLabel = qualityLabel
        self.shortQualityLabel = shortQualityLabel
        self.bitrate = bitrate
        self.itag = itag
        self.isHLS = isHLS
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
        qualityLabel: String = "标准音频",
        shortQualityLabel: String = "标准",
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
            return "网络请求失败（HTTP \(code)），请检查网络连接或代理"
        case .apiError(let message):
            return "音源接口返回异常：\(message)"
        case .streamNotFound:
            return "未获取到 iOS 可播放的音频流，请稍后重试或切换代理节点"
        case .decodingFailed(let detail):
            return "数据解析失败：\(detail)"
        }
    }
}

protocol AudioSourceProtocol: Sendable {
    var id: String { get }
    var name: String { get }
    func search(keyword: String, page: Int, scope: SearchScope) async throws -> [Track]
    func resolveStream(for track: Track) async throws -> ResolvedAudioStream
}

extension AudioSourceProtocol {
    func search(keyword: String, page: Int) async throws -> [Track] {
        try await search(keyword: keyword, page: page, scope: .songs)
    }
}
