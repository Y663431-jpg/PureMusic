import SwiftUI
import UIKit

final class ImageMemoryCache {
    static let shared = ImageMemoryCache()
    private let cache = NSCache<NSString, UIImage>()

    private init() {
        cache.countLimit = 200
        cache.totalCostLimit = 64 * 1024 * 1024
    }

    func image(forKey key: String) -> UIImage? {
        cache.object(forKey: key as NSString)
    }

    func insert(_ image: UIImage, forKey key: String) {
        cache.setObject(image, forKey: key as NSString)
    }
}

/// 严格按容器边界裁剪的 1:1 高清专辑封面组件，使用 overlay + clipped 防止原图撑破父级布局。
struct ArtworkView: View {
    let url: URL?
    var cornerRadius: CGFloat = 12
    var fallbackURLs: [URL] = []
    @State private var loadedImage: UIImage?

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)

        Color.clear
            .overlay {
                ZStack {
                    LinearGradient(
                        colors: [Color.white.opacity(0.14), Color.white.opacity(0.05)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )

                    if let image = loadedImage {
                        Image(uiImage: image)
                            .resizable()
                            .scaledToFill()
                    } else {
                        Image(systemName: "music.note")
                            .font(.system(size: 22, weight: .medium))
                            .foregroundStyle(.white.opacity(0.45))
                    }
                }
            }
            .clipped()
            .clipShape(shape)
            .contentShape(shape)
            .task(id: [url].compactMap { $0 } + fallbackURLs) {
                await loadArtwork()
            }
    }

    private func loadArtwork() async {
        loadedImage = nil
        for candidate in [url].compactMap({ $0 }) + fallbackURLs {
            guard !Task.isCancelled else { return }
            let key = candidate.absoluteString
            if let cached = ImageMemoryCache.shared.image(forKey: key) {
                loadedImage = cached
                return
            }
            var request = URLRequest(url: candidate)
            if !fallbackURLs.isEmpty { request.timeoutInterval = 6 }
            request.setValue(DomesticMusicAggregatorSource.browserUserAgent, forHTTPHeaderField: "User-Agent")
            guard let (data, response) = try? await URLSession.shared.data(for: request),
                  !Task.isCancelled,
                  (200..<300).contains((response as? HTTPURLResponse)?.statusCode ?? 200),
                  let image = UIImage(data: data) else { continue }
            ImageMemoryCache.shared.insert(image, forKey: key)
            loadedImage = image
            return
        }
    }
}
