import Foundation

/// 预留自定义后端音源实现，对接设置页配置的 API Base URL。
/// 约定接口格式：
/// - 搜索：GET {baseURL}/search?keyword={kw}&page={page}
///   返回 JSON：[{ "id": "...", "title": "...", "artist": "...", "album": "...", "cover": "...", "duration": 215 }]
/// - 播放流：GET {baseURL}/stream?id={id}
///   返回 JSON：{ "url": "https://...", "headers": { "User-Agent": "..." }, "quality": "256K AAC" }
final class CustomAPIAudioSource: AudioSourceProtocol, @unchecked Sendable {
    let id = "custom_api"
    let name = "自定义音源 API"

    private let baseURLString: String
    private let session: URLSession

    init(baseURLString: String, session: URLSession = .shared) {
        self.baseURLString = baseURLString
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        self.session = session
    }

    func search(
        keyword: String,
        page: Int = 1,
        scope: SearchScope = .songs
    ) async throws -> [Track] {
        _ = scope
        let trimmed = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw AudioSourceError.emptyKeyword }

        var components = URLComponents(string: "\(baseURLString)/search")
        components?.queryItems = [
            URLQueryItem(name: "keyword", value: trimmed),
            URLQueryItem(name: "page", value: String(max(1, page)))
        ]
        guard let url = components?.url else { throw AudioSourceError.invalidURL }

        let (data, response) = try await session.data(from: url)
        guard let http = response as? HTTPURLResponse else {
            throw AudioSourceError.invalidResponse
        }
        guard (200...299).contains(http.statusCode) else {
            throw AudioSourceError.httpError(http.statusCode)
        }

        struct CustomSearchItem: Decodable {
            let id: String
            let title: String
            let artist: String?
            let album: String?
            let cover: String?
            let duration: TimeInterval?
        }

        let items = try JSONDecoder().decode([CustomSearchItem].self, from: data)
        return items.map { item in
            Track(
                id: "custom_\(item.id)",
                videoId: item.id,
                title: item.title,
                artist: item.artist ?? "未知歌手",
                album: item.album,
                coverURLString: item.cover ?? "",
                duration: item.duration ?? 0,
                sourceID: id
            )
        }
    }

    func resolveStream(for track: Track) async throws -> ResolvedAudioStream {
        var components = URLComponents(string: "\(baseURLString)/stream")
        components?.queryItems = [
            URLQueryItem(name: "id", value: track.videoId)
        ]
        guard let url = components?.url else { throw AudioSourceError.invalidURL }

        let (data, response) = try await session.data(from: url)
        guard let http = response as? HTTPURLResponse else {
            throw AudioSourceError.invalidResponse
        }
        guard (200...299).contains(http.statusCode) else {
            throw AudioSourceError.httpError(http.statusCode)
        }

        struct CustomStreamResponse: Decodable {
            let url: String
            let headers: [String: String]?
            let quality: String?
        }

        let decoded = try JSONDecoder().decode(CustomStreamResponse.self, from: data)
        guard let streamURL = URL(string: decoded.url) else {
            throw AudioSourceError.streamNotFound
        }
        let label = decoded.quality ?? "自定义音源"
        return ResolvedAudioStream(
            url: streamURL,
            headers: decoded.headers ?? [:],
            qualityLabel: label,
            shortQualityLabel: label
        )
    }
}
