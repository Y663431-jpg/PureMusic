import Foundation

struct ResolvedAudioStream: Hashable {
    let url: URL
    let headers: [String: String]
    let backupURLs: [URL]

    init(url: URL, headers: [String: String] = [:], backupURLs: [URL] = []) {
        self.url = url
        self.headers = headers
        self.backupURLs = backupURLs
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
    func search(keyword: String, page: Int) async throws -> [Track]
    func resolveStream(for track: Track) async throws -> ResolvedAudioStream
}
