import SwiftUI
import UIKit

final class ImageMemoryCache: @unchecked Sendable {
    static let shared = ImageMemoryCache()
    private let cache = NSCache<NSString, UIImage>()
    private let lock = NSLock()
    private var inFlight: [String: Task<UIImage?, Never>] = [:]

    private init() {
        cache.countLimit = 240
        cache.totalCostLimit = 48 * 1024 * 1024
    }

    func image(forKey key: String) -> UIImage? {
        cache.object(forKey: key as NSString)
    }

    func insert(_ image: UIImage, forKey key: String) {
        let cost = Int(image.size.width * image.size.height * image.scale * image.scale * 4)
        cache.setObject(image, forKey: key as NSString, cost: max(1, cost))
    }

    func load(url: URL, targetPixelSize: CGFloat, timeout: TimeInterval = 12) async -> UIImage? {
        let cacheKey = "\(url.absoluteString)#\(Int(targetPixelSize))"
        if let hit = image(forKey: cacheKey) {
            return hit
        }
        if let rawHit = image(forKey: url.absoluteString) {
            return rawHit
        }

        lock.lock()
        if let existing = inFlight[cacheKey] {
            lock.unlock()
            return await existing.value
        }
        let task = Task.detached(priority: .userInitiated) { [weak self] () -> UIImage? in
            var request = URLRequest(url: url)
            request.timeoutInterval = timeout
            request.cachePolicy = .returnCacheDataElseLoad
            request.setValue(DomesticMusicAggregatorSource.browserUserAgent, forHTTPHeaderField: "User-Agent")
            if let host = url.host?.lowercased() {
                if host.contains("kuwo.cn") {
                    request.setValue("https://www.kuwo.cn/", forHTTPHeaderField: "Referer")
                } else if host.contains("126.net") || host.contains("163.com") {
                    request.setValue("https://music.163.com/", forHTTPHeaderField: "Referer")
                }
            }
            guard let (data, response) = try? await URLSession.shared.data(for: request),
                  !Task.isCancelled,
                  (200..<300).contains((response as? HTTPURLResponse)?.statusCode ?? 200),
                  let rawImage = UIImage(data: data) else {
                return nil
            }
            let maxSide = max(rawImage.size.width * rawImage.scale, rawImage.size.height * rawImage.scale)
            let decoded: UIImage
            if maxSide > targetPixelSize * 1.25,
               let thumb = rawImage.preparingThumbnail(of: CGSize(width: targetPixelSize, height: targetPixelSize)) {
                decoded = thumb
            } else {
                decoded = rawImage.preparingForDisplay() ?? rawImage
            }
            self?.insert(decoded, forKey: cacheKey)
            return decoded
        }
        inFlight[cacheKey] = task
        lock.unlock()

        let result = await task.value
        lock.lock()
        inFlight.removeValue(forKey: cacheKey)
        lock.unlock()
        return result
    }
}

/// 严格按容器边界裁剪的 1:1 高清专辑封面组件：
/// - 同步命中内存缓存零闪烁；
/// - 后台线程解码并按目标像素降采样，杜绝滚动列表主线程掉帧；
/// - 内置同 URL 请求去重。
struct ArtworkView: View {
    let url: URL?
    var cornerRadius: CGFloat = 12
    var fallbackURLs: [URL] = []
    var decodePixelSize: CGFloat = 320
    var fixedSize: CGSize? = nil
    @State private var loadedImage: UIImage?
    @State private var loadedKey: String?

    private var candidateURLs: [URL] {
        [url].compactMap { $0 } + fallbackURLs
    }

    private var taskKey: String {
        candidateURLs.map(\.absoluteString).joined(separator: "|") + "#\(Int(decodePixelSize))"
    }

    private var cachedSyncImage: UIImage? {
        guard let primary = url else { return nil }
        return ImageMemoryCache.shared.image(forKey: "\(primary.absoluteString)#\(Int(decodePixelSize))")
            ?? ImageMemoryCache.shared.image(forKey: primary.absoluteString)
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let displayImage = (loadedKey == taskKey ? loadedImage : nil) ?? cachedSyncImage

        Group {
            if let fixedSize {
                ZStack {
                    Color.white.opacity(0.08)

                    if let image = displayImage {
                        Image(uiImage: image)
                            .resizable()
                            .scaledToFill()
                            .frame(width: fixedSize.width, height: fixedSize.height)
                            .clipped()
                    } else {
                        Image(systemName: "music.note")
                            .font(.system(size: 20, weight: .medium))
                            .foregroundStyle(.white.opacity(0.38))
                    }
                }
                .frame(width: fixedSize.width, height: fixedSize.height)
                .clipShape(shape)
                .contentShape(shape)
            } else {
                Color.clear
                    .overlay {
                        ZStack {
                            Color.white.opacity(0.08)

                            if let image = displayImage {
                                Image(uiImage: image)
                                    .resizable()
                                    .scaledToFill()
                            } else {
                                Image(systemName: "music.note")
                                    .font(.system(size: 20, weight: .medium))
                                    .foregroundStyle(.white.opacity(0.38))
                            }
                        }
                    }
                    .clipped()
                    .clipShape(shape)
                    .contentShape(shape)
            }
        }
        .task(id: taskKey) {
            await loadArtwork()
        }
    }

    private func loadArtwork() async {
        if let hit = cachedSyncImage {
            loadedImage = hit
            loadedKey = taskKey
            return
        }
        let currentTaskKey = taskKey
        let timeout: TimeInterval = fallbackURLs.isEmpty ? 12 : 6
        for candidate in candidateURLs {
            guard !Task.isCancelled else { return }
            if let img = await ImageMemoryCache.shared.load(
                url: candidate,
                targetPixelSize: decodePixelSize,
                timeout: timeout
            ) {
                guard !Task.isCancelled else { return }
                loadedImage = img
                loadedKey = currentTaskKey
                return
            }
        }
    }
}

