import Foundation

enum SearchPreference: String, CaseIterable, Identifiable, Sendable {
    case highQualityMusic
    case standard

    var id: String { rawValue }

    var title: String {
        switch self {
        case .highQualityMusic: return "高音质音乐优先"
        case .standard: return "综合默认"
        }
    }
}

struct AudioStreamCandidate: Identifiable, Hashable, Sendable {
    let id: String
    let url: URL
    let backupURLs: [URL]
    let qualityLabel: String
    let shortQualityLabel: String
    let bandwidth: Int
    let streamID: Int

    init(
        url: URL,
        backupURLs: [URL] = [],
        qualityLabel: String,
        shortQualityLabel: String,
        bandwidth: Int = 0,
        streamID: Int = 0
    ) {
        self.id = "\(streamID)_\(bandwidth)_\(url.absoluteString.hashValue)"
        self.url = url
        self.backupURLs = backupURLs
        self.qualityLabel = qualityLabel
        self.shortQualityLabel = shortQualityLabel
        self.bandwidth = bandwidth
        self.streamID = streamID
    }
}

struct ResolvedAudioStream: Hashable, Sendable {
    let url: URL
    let headers: [String: String]
    let backupURLs: [URL]
    let qualityLabel: String
    let shortQualityLabel: String
    let candidates: [AudioStreamCandidate]

    init(
        url: URL,
        headers: [String: String] = [:],
        backupURLs: [URL] = [],
        qualityLabel: String = "标准音质",
        shortQualityLabel: String = "标准",
        candidates: [AudioStreamCandidate] = []
    ) {
        self.url = url
        self.headers = headers
        self.backupURLs = backupURLs
        self.qualityLabel = qualityLabel
        self.shortQualityLabel = shortQualityLabel
        if candidates.isEmpty {
            self.candidates = [
                AudioStreamCandidate(
                    url: url,
                    backupURLs: backupURLs,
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
    case apiError(Int, String)
    case wbiKeyUnavailable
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
        case .apiError(let code, let message):
            return "音源接口错误（\(code)）：\(message)"
        case .wbiKeyUnavailable:
            return "无法获取 Bilibili WBI 签名密钥，请稍后重试"
        case .streamNotFound:
            return "未找到可播放的音频流地址"
        case .decodingFailed(let detail):
            return "数据解析失败：\(detail)"
        }
    }
}

protocol AudioSourceProtocol: Sendable {
    var id: String { get }
    var name: String { get }
    func search(keyword: String, page: Int, preference: SearchPreference) async throws -> [Track]
    func resolveStream(for track: Track) async throws -> ResolvedAudioStream
}

extension AudioSourceProtocol {
    func search(keyword: String, page: Int) async throws -> [Track] {
        try await search(keyword: keyword, page: page, preference: .highQualityMusic)
    }
}
